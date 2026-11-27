#!/bin/bash
# GPU job on ONE full node (4 x A100-40GB): PostgreSQL (TPC-H SF 10) + vLLM serving Qwen3-32B with TP = 4,
# then the agent experiments given as arguments, run in order. Submit from the repo root:
#   sbatch --time=00:45:00 perlmutter/run.sbatch smoke timings
#   sbatch --time=01:30:00 perlmutter/run.sbatch smoke timings pilot:q10_returned_customer pilot:q9_green_profit
#   sbatch --time=07:00:00 perlmutter/run.sbatch smoke timings sweep:q11_german_stock_part concurrent:q11_german_stock_part ...
#   (see perlmutter/README.md for the full 7-task commands; Slurm bills only the time actually used)
# Steps:
#   smoke            1 sequential aware run of 4 agents on Q10 and on Q5; prints PASS/FAIL (answers, tool calls,
#                    reuse). On FAIL the remaining steps are skipped.
#   pilot:TASK       small comparison, $PREPS reps (2): sequential direct vs aware, and staggered (3 s) direct vs
#                    aware-live -> $OUT/pilot/TASK-{sequential,staggered}/
#   timings          reference query timings on this node
#   sweep:TASK       sequential, direct vs aware, $REPS reps          -> $OUT/TASK/
#   concurrent:TASK  parallel + staggered (3 s gap) x direct/aware/aware-live, $CREPS reps -> $OUT/concurrent-TASK/
# Env: OUT (results/perlmutter-qwen32b), REPS (5), CREPS (3): the same reps as Haiku batch 2 (results/tpch-sf10-b2).
# Cost: 1 node-hour per hour (regular QOS).
# vLLM flags = dbkv's full-node set (slurm/node_lib.sh): TP 4, util 0.9, max len 32768, prefix caching, hermes tool parser.
#SBATCH --job-name=agentsql_gpu
#SBATCH --account=m4999_g
#SBATCH --constraint=gpu          # 40 GB and 80 GB A100 nodes: a bigger pool, so a shorter queue wait
#SBATCH --qos=regular
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --gpus-per-node=4
#SBATCH --cpus-per-task=128
#SBATCH --time=03:00:00
#SBATCH --output=logs/%x-%j.out
set -uo pipefail
source perlmutter/env.sh
source perlmutter/pg.sh
OUT=${OUT:-results/perlmutter-qwen32b}; REPS=${REPS:-5}; CREPS=${CREPS:-3}; PREPS=${PREPS:-2}; STOP=0
mkdir -p "$OUT/pilot"
[[ $# -gt 0 ]] || { echo "usage: sbatch perlmutter/run.sbatch STEP..."; exit 1; }
VLLM_PID=
cleanup() { [[ -n $VLLM_PID ]] && kill -- -"$VLLM_PID" 2>/dev/null; pg_down; }
trap cleanup EXIT
export PGPASSWORD=bench

# --- node check: 4 x A100-SXM4, all the same size (40 GB or 80 GB; the type is recorded in machine-<job>.txt).
# We compare cache arms within one job, so either size is fine; all arms of a job run on the same node. ---
q=$(nvidia-smi --query-gpu=name,memory.total --format=csv,noheader,nounits)
echo "$q" | sed 's/^/gpu: /'
bad=$(echo "$q" | awk -F', ' '$1 !~ /A100-SXM4/ || !(($2 > 39000 && $2 < 45000) || ($2 > 79000 && $2 < 85000))' | grep -c .)
sizes=$(echo "$q" | awk -F', ' '{print $2}' | sort -u | grep -c .)
[[ $(echo "$q" | grep -c .) -ge 4 && $bad -eq 0 && $sizes -eq 1 ]] || { echo "NODE CHECK FAILED"; exit 1; }
{ echo "date: $(date -u +%FT%TZ)"; echo "job: ${SLURM_JOB_ID:-local} host: $(hostname)"; echo "$q"
  lscpu | grep -E 'Model name|^CPU\(s\)'; free -g | head -2; postgres --version
  echo "repo: $(git rev-parse --short HEAD)"; } > "$OUT/machine-${SLURM_JOB_ID:-local}.txt"

# --- Postgres ---
pg_up || exit 1
uv run --frozen python -c "import psycopg; psycopg.connect('postgresql://bench:bench@127.0.0.1:55440/tpch').execute('SELECT sf FROM tpch_meta').fetchone()" \
  || { echo "TPC-H not loaded: run perlmutter/load.sbatch first"; exit 1; }

# --- vLLM ---
LOG=$AGENTSQL_DATA/logs/vllm-${SLURM_JOB_ID:-local}.log
echo "$(date -Is) starting vLLM $AGENTSQL_VLLM_MODEL (log $LOG)"
# Same environment as dbkv's jobs: the Python module loaded and the venv activated (in a subshell, so our own
# client keeps using uv's env). exec + setsid keep the PID = the process group we kill at the end.
(
  module load "$AGENTSQL_PY_MODULE" >/dev/null 2>&1
  source "$AGENTSQL_VLLM_ENV/bin/activate"
  exec setsid vllm serve "$AGENTSQL_VLLM_MODEL" --port "$AGENTSQL_VLLM_PORT" \
    --tensor-parallel-size 4 --gpu-memory-utilization 0.9 --max-model-len 32768 \
    --enable-prefix-caching --seed 0 --enable-auto-tool-choice --tool-call-parser hermes
) > "$LOG" 2>&1 &
VLLM_PID=$!
t0=$SECONDS
until curl -sf "http://127.0.0.1:$AGENTSQL_VLLM_PORT/health" >/dev/null; do
  kill -0 $VLLM_PID 2>/dev/null || { echo "vLLM died"; tail -60 "$LOG"; exit 1; }
  (( SECONDS - t0 > 1500 )) && { echo "vLLM not up after 25 min"; tail -60 "$LOG"; exit 1; }
  sleep 5
done
echo "$(date -Is) vLLM up after $((SECONDS - t0)) s"; grep -E "GPU KV cache size|Maximum concurrency" "$LOG" | tail -2

V=(--backend vllm --model "$AGENTSQL_VLLM_MODEL")
for step in "$@"; do
  echo; echo "===== $(date -Is) step $step"
  case $step in
    smoke)
      mkdir -p "$OUT/smoke"
      for t in q10_returned_customer q5_nation_revenue; do
        uv run --frozen python run_agents.py "${V[@]}" --dataset tpch --task $t --agents 4 --scenario paraphrase \
          --schedule sequential --aware --log "$OUT/smoke/$t.jsonl"
      done
      uv run --frozen python - "$OUT/smoke" <<'PY' || { echo "SMOKE FAILED: skipping the remaining steps"; STOP=1; }
import glob, json, sys
ok = True
for f in sorted(glob.glob(sys.argv[1] + "/*.jsonl")):
    ev = [json.loads(l) for l in open(f)]
    fin = [e for e in ev if e["type"] == "final"]
    errs = [e for e in ev if e["type"] == "llm_error"]
    tools = [e for e in ev if e["type"] == "tool"]
    hits = [e for e in tools if e.get("tool") == "run_sql" and e["agent"] > 0 and (e.get("hit") or e.get("coalesced"))]
    correct = sum(bool(e.get("correct")) for e in fin)
    print(f"{f.split('/')[-1]}: answers {len(fin)}/4, correct {correct}, tool calls {len(tools)}, "
          f"llm errors {len(errs)}, follower reuse {len(hits)}")
    ok &= len(fin) == 4 and correct >= 3 and not errs and len(tools) > 0
print("SMOKE PASS" if ok else "SMOKE FAIL (check the logs before any sweep)")
sys.exit(0 if ok else 1)
PY
      ;;
    timings) uv run --frozen python scripts/load_tpch.py --time-only | tee "$OUT/reference_timings_gpu_node.txt" ;;
    sweep:*)
      t=${step#sweep:}
      uv run --frozen python sweep.py "${V[@]}" --dataset tpch --task "$t" --delays 0 --schedules sequential \
        --arms direct,aware --reps "$REPS" --out "$OUT/$t" 2>&1 | tee "$OUT/$t.out" ;;
    concurrent:*)
      t=${step#concurrent:}
      uv run --frozen python sweep.py "${V[@]}" --dataset tpch --task "$t" --delays 0 --schedules parallel,staggered \
        --gap 3 --arms direct,aware,aware-live --reps "$CREPS" --out "$OUT/concurrent-$t" 2>&1 | tee "$OUT/concurrent-$t.out" ;;
    pilot:*)
      t=${step#pilot:}
      uv run --frozen python sweep.py "${V[@]}" --dataset tpch --task "$t" --delays 0 --schedules sequential \
        --arms direct,aware --reps "$PREPS" --out "$OUT/pilot/$t-sequential" 2>&1 | tee "$OUT/pilot/$t-sequential.out"
      uv run --frozen python sweep.py "${V[@]}" --dataset tpch --task "$t" --delays 0 --schedules staggered \
        --gap 3 --arms direct,aware-live --reps "$PREPS" --out "$OUT/pilot/$t-staggered" 2>&1 | tee "$OUT/pilot/$t-staggered.out" ;;
    *) echo "unknown step $step" ;;
  esac
  [[ $STOP == 1 ]] && break
done
head -300 "$LOG" > "$OUT/vllm-${SLURM_JOB_ID:-local}-startup.log" 2>/dev/null   # server config + startup; full log stays in $LOG
echo "$(date -Is) done"
