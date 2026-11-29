#!/usr/bin/env bash
# RunPod pod setup for the Qwen3-32B head-start run (mirrors perlmutter/setup.sh + load.sbatch).
# Log: /root/setup.log. Ends with "SETUP DONE" or "SETUP FAILED <step>".
set -uo pipefail
fail() { echo "SETUP FAILED $1"; exit 1; }
export HF_HOME=/root/hf UV_CACHE_DIR=/root/cache/uv PIP_CACHE_DIR=/root/cache/pip
echo "== $(date -u +%FT%TZ) clone"
[ -d /root/sysml-project ] || git clone -q https://github.com/heyuday/sysml-project /root/sysml-project || fail clone
cd /root/sysml-project && git checkout -q 30a27f2 || fail checkout
echo "repo: $(git rev-parse --short HEAD)"
echo "== vLLM venv (vllm 0.33.0, as on Perlmutter) + model download, in the background"
(
  python3 -m venv /root/vllm-env && /root/vllm-env/bin/pip install -q --upgrade pip \
    && /root/vllm-env/bin/pip install -q vllm==0.33.0 \
    && /root/vllm-env/bin/python -c "import vllm, torch; print('vllm', vllm.__version__, '| torch', torch.__version__)" \
    && /root/vllm-env/bin/hf download Qwen/Qwen3-32B --exclude "*.pth" >/root/hf-download.log 2>&1 \
    && echo VLLM_AND_MODEL_OK || echo VLLM_OR_MODEL_FAILED
) > /root/vllm-setup.log 2>&1 &
VPID=$!
echo "== Postgres 16 + client env (scripts/setup_cloud.sh, unchanged)"
apt-get update -qq >/dev/null && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq postgresql postgresql-contrib >/dev/null || fail apt
bash scripts/setup_cloud.sh || fail setup_cloud
postgres_bin=$(ls -d /usr/lib/postgresql/*/bin | tail -1); "$postgres_bin/postgres" --version
OUT=results/runpod-qwen32b; mkdir -p "$OUT"
{ echo "date: $(date -u +%FT%TZ)"; echo "host: RunPod pod ${RUNPOD_POD_ID:-?} (secure cloud, US-MD-1)"
  nvidia-smi --query-gpu=name,memory.total,driver_version --format=csv,noheader
  lscpu | grep -E 'Model name|^CPU\(s\)'; echo "nproc: $(nproc)"; free -g | head -2; df -h / | tail -1
  "$postgres_bin/postgres" --version; echo "repo: $(git rev-parse --short HEAD)"; } > "$OUT/machine.txt"
echo "== $(date -u +%FT%TZ) TPC-H SF 10 load"
export PGPASSWORD=bench
uv run python scripts/load_tpch.py --sf 10 2>&1 | tee "$OUT/load.txt" || fail load
grep -q "ANALYZE done" "$OUT/load.txt" || fail load
uv run python scripts/load_tpch.py --time-only 2>&1 | tee "$OUT/reference_timings_cpu_only.txt"
uv run pytest -q 2>&1 | tail -3
echo "== $(date -u +%FT%TZ) waiting for vLLM install + model download"
wait $VPID; cat /root/vllm-setup.log
grep -q VLLM_AND_MODEL_OK /root/vllm-setup.log || fail vllm_or_model
echo "SETUP DONE $(date -u +%FT%TZ)"
