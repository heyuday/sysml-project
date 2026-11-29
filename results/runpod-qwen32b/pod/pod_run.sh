#!/usr/bin/env bash
# RunPod run loop: the same steps and arguments as perlmutter/run.sbatch (timings, sweep:TASK, concurrent:TASK),
# minus Slurm/modules. vLLM differences (one 80 GB GPU instead of 4 x 40 GB): --tensor-parallel-size 1,
# --gpu-memory-utilization 0.95, --max-model-len 16384 (largest agent call so far: 3.6k tokens Qwen, 5.5k Haiku).
# Log: /root/run.log. Each step prints "===== <date> step <name>"; the end prints "RUN DONE".
set -uo pipefail
cd /root/sysml-project
export HF_HOME=/root/hf UV_CACHE_DIR=/root/cache/uv PGPASSWORD=bench
export AGENTSQL_VLLM_MODEL=Qwen/Qwen3-32B AGENTSQL_VLLM_URL=http://127.0.0.1:8000/v1
OUT=results/runpod-qwen32b; REPS=5; CREPS=3; mkdir -p "$OUT"
LOG=/root/vllm.log
echo "$(date -Is) starting vLLM (log $LOG)"
PATH=/root/vllm-env/bin:$PATH VIRTUAL_ENV=/root/vllm-env setsid /root/vllm-env/bin/vllm serve Qwen/Qwen3-32B --port 8000 \
  --tensor-parallel-size 1 --gpu-memory-utilization 0.95 --max-model-len 16384 \
  --enable-prefix-caching --seed 0 --enable-auto-tool-choice --tool-call-parser hermes > "$LOG" 2>&1 &
VLLM_PID=$!
trap 'kill -- -$VLLM_PID 2>/dev/null' EXIT
t0=$SECONDS
until curl -sf http://127.0.0.1:8000/health >/dev/null; do
  kill -0 $VLLM_PID 2>/dev/null || { echo "vLLM died"; tail -60 "$LOG"; exit 1; }
  (( SECONDS - t0 > 1500 )) && { echo "vLLM not up after 25 min"; tail -60 "$LOG"; exit 1; }
  sleep 5
done
echo "$(date -Is) vLLM up after $((SECONDS - t0)) s"; grep -E "GPU KV cache size|Maximum concurrency" "$LOG" | tail -2
V=(--backend vllm --model Qwen/Qwen3-32B)
for step in "$@"; do
  echo; echo "===== $(date -Is) step $step"
  case $step in
    timings) uv run python scripts/load_tpch.py --time-only | tee "$OUT/reference_timings_gpu_node.txt" ;;
    sweep:*)
      t=${step#sweep:}
      uv run python sweep.py "${V[@]}" --dataset tpch --task "$t" --delays 0 --schedules sequential \
        --arms direct,aware --reps "$REPS" --out "$OUT/$t" 2>&1 | tee "$OUT/$t.out" ;;
    concurrent:*)
      t=${step#concurrent:}
      uv run python sweep.py "${V[@]}" --dataset tpch --task "$t" --delays 0 --schedules parallel,staggered \
        --gap 3 --arms direct,aware,aware-live --reps "$CREPS" --out "$OUT/concurrent-$t" 2>&1 | tee "$OUT/concurrent-$t.out" ;;
    *) echo "unknown step $step" ;;
  esac
done
head -300 "$LOG" > "$OUT/vllm-startup.log"
echo "RUN DONE $(date -Is)"
