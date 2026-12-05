#!/usr/bin/env bash
#SBATCH --job-name=w3-vanilla-q8b
#SBATCH --account=m4999_g
#SBATCH --qos=shared
#SBATCH --constraint=gpu&hbm40g
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --gpus=1
#SBATCH --cpus-per-task=32
#SBATCH --time=04:00:00
#SBATCH --output=/pscratch/sd/u/ut25/w3-vanilla/logs/%j.out
# W3 vanilla accuracy baseline: Qwen3-8B alone on the 1,000-question W3 pilot.
# Frozen DuckDB agent (dbkv defc2fa, unmodified), no SQL cache / catalog / router / few-shot / suffix decoding.
# vLLM 0.33.0 on one A100-40GB with MadBonzz's run_node.sbatch flags minus --speculative-config.
set -uo pipefail
W=/pscratch/sd/u/ut25/w3-vanilla
OUT=$W/runs/${SLURM_JOB_ID:?}
ENV=/pscratch/sd/u/ut25/envs/agentsql-vllm
MODEL=/pscratch/sd/u/ut25/huggingface/hub/models--Qwen--Qwen3-8B/snapshots/b968826d9c46dd6066d109eabc6255188de91218
PILOT=/global/cfs/cdirs/m4999/team19/shared/w3-router-pilot-1k
STREAM=$PILOT/pilot-shared.jsonl
BRIEFS=/global/cfs/cdirs/m4999/team19/ap2568/dbkv-data/w3
PORT=8000
URL=http://127.0.0.1:$PORT
BUDGET_S=$((4*3600 - 15*60))   # stop the agent 15 min before the wall limit so results are always written
STALL_S=$((30*60))             # no finished question for 30 min -> restart the driver
MAX_ATTEMPTS=4                 # driver (re)starts for the full run
mkdir -p "$OUT"
cd "$OUT"
log() { echo "[$(date +%T) +${SECONDS}s] $*"; }

export HF_HOME=/pscratch/sd/u/ut25/huggingface HF_HUB_OFFLINE=1
export VLLM_CACHE_ROOT=/pscratch/sd/u/ut25/cache/vllm TRITON_CACHE_DIR=/pscratch/sd/u/ut25/cache/triton
export FLASHINFER_WORKSPACE_BASE=/pscratch/sd/u/ut25/cache TORCHINDUCTOR_CACHE_DIR=/pscratch/sd/u/ut25/cache/inductor
export VLLM_USE_V2_MODEL_RUNNER=0
export VIRTUAL_ENV=$ENV PATH="$ENV/bin:$PATH"
py_headers=$(python -c 'import sysconfig; print(sysconfig.get_path("include"))')
[[ -r $py_headers/Python.h ]] || py_headers=/opt/cray/pe/python/3.11.7/include/python3.11
export CPATH="$py_headers${CPATH:+:$CPATH}"

# Provenance
cp "$0" "$OUT/job.sbatch" 2>/dev/null || cp "$W/job.sbatch" "$OUT/job.sbatch"
cp "$W/driver.py" "$OUT/"; mkdir -p "$OUT/agent"; cp "$W/agent/"{run_w.py,tools_duckdb.py,SHA256SUMS} "$OUT/agent/"
(cd "$OUT/agent" && sha256sum -c SHA256SUMS) || { log "agent files changed"; exit 2; }
python -m pip freeze > "$OUT/pip-freeze.txt"
echo "$MODEL" > "$OUT/model-path.txt"
nvidia-smi --query-gpu=uuid,name,memory.total,driver_version --format=csv > "$OUT/gpu.csv"
log "node $(hostname) mem_limit=$(cat /sys/fs/cgroup/memory.max 2>/dev/null || echo ?)"

pids=()
cleanup() { for p in "${pids[@]}"; do kill -TERM -- "-$p" 2>/dev/null; done; sleep 5
            for p in "${pids[@]}"; do kill -KILL -- "-$p" 2>/dev/null; done; }
trap cleanup EXIT
setsid nvidia-smi --query-gpu=timestamp,utilization.gpu,memory.used,power.draw --format=csv,nounits -l 30 \
    > "$OUT/gpu-samples.csv" 2>/dev/null & pids+=("$!")

VLLM_PID=
start_vllm() {
    setsid "$ENV/bin/python" "$ENV/bin/vllm" serve "$MODEL" \
        --served-model-name Qwen/Qwen3-8B --port $PORT --host 127.0.0.1 --tensor-parallel-size 1 \
        --max-model-len 32768 --gpu-memory-utilization 0.90 --seed 0 --enable-prefix-caching \
        --enable-per-request-metrics --enable-prompt-tokens-details --enable-auto-tool-choice \
        --tool-call-parser hermes --no-async-scheduling >> "$OUT/server.log" 2>&1 &
    VLLM_PID=$!; pids+=("$VLLM_PID")
    local t0=$SECONDS
    until curl -fsS --max-time 5 "$URL/health" >/dev/null 2>&1; do
        kill -0 "$VLLM_PID" 2>/dev/null || { log "vLLM exited during startup"; return 1; }
        (( SECONDS - t0 < 1200 )) || { log "vLLM startup timed out"; return 1; }
        sleep 5
    done
    log "vLLM up after $((SECONDS - t0)) s"
}
restart_vllm() { kill -TERM -- "-$VLLM_PID" 2>/dev/null; sleep 15; kill -KILL -- "-$VLLM_PID" 2>/dev/null; start_vllm; }

run_driver() {  # $1=n $2=outdir; the driver is the OOM killer's preferred victim (it holds the DuckDB connections)
    ( echo 900 > /proc/self/oom_score_adj 2>/dev/null
      exec setsid python "$W/driver.py" --agent-dir "$OUT/agent" --stream "$STREAM" --n "$1" \
          --brief-dir "$BRIEFS" --url "$URL" --concurrency 8 --out "$2" ) >> "$2.log" 2>&1 &
    DRIVER_PID=$!
}
ndone() { [[ -f $1/tasks.jsonl ]] && wc -l < "$1/tasks.jsonl" || echo 0; }

# Supervise one driver: stall, vLLM-health and wall-clock watchdogs. Returns when the driver exits or is killed.
supervise() {  # $1=outdir
    local last=$(ndone "$1") t_last=$SECONDS bad=0
    while kill -0 "$DRIVER_PID" 2>/dev/null; do
        sleep 30
        local n=$(ndone "$1")
        if (( n != last )); then last=$n; t_last=$SECONDS; fi
        if curl -fsS --max-time 10 "$URL/health" >/dev/null 2>&1; then bad=0; else bad=$((bad+1)); fi
        if (( SECONDS > BUDGET_S )); then log "time budget reached at $n done; stopping driver"; STOP=1
        elif (( SECONDS - t_last > STALL_S )); then log "no progress for $STALL_S s at $n done; restarting driver"
        elif (( bad >= 10 )); then log "vLLM unhealthy for 5 min; restarting vLLM and driver"; NEED_VLLM=1
        else continue; fi
        kill -TERM -- "-$DRIVER_PID" 2>/dev/null; sleep 10; kill -KILL -- "-$DRIVER_PID" 2>/dev/null
        break
    done
    wait "$DRIVER_PID" 2>/dev/null; log "driver exited rc=$? done=$(ndone "$1")"
}

start_vllm || exit 1

# 1) Smoke test: first 20 questions; need >= 15 with a final answer.
log "smoke test"
STOP=0; NEED_VLLM=0
run_driver 20 "$OUT/smoke"; supervise "$OUT/smoke"
answered=$(python -c "import json,sys; print(sum(json.loads(l)['status']=='answered' for l in open(sys.argv[1])))" \
           "$OUT/smoke/tasks.jsonl" 2>/dev/null || echo 0)
log "smoke: $answered/20 answered"
if (( answered < 15 )); then log "SMOKE FAILED: fewer than 15 of 20 answered; stopping"; exit 3; fi

# 2) Full run: all 1,000, resumable, up to MAX_ATTEMPTS driver starts.
for attempt in $(seq 1 $MAX_ATTEMPTS); do
    STOP=0; NEED_VLLM=0
    log "full run attempt $attempt (done so far $(ndone "$OUT/full"))"
    run_driver 1000 "$OUT/full"; supervise "$OUT/full"
    (( $(ndone "$OUT/full") >= 1000 )) && break
    (( STOP )) && break
    if (( NEED_VLLM )) || ! curl -fsS --max-time 10 "$URL/health" >/dev/null 2>&1; then restart_vllm || break; fi
done
log "full run finished with $(ndone "$OUT/full")/1000 questions"
python "$W/analyze.py" "$OUT" > "$OUT/analyze.log" 2>&1 || log "analysis failed (rerun on login node)"
log "job done"
