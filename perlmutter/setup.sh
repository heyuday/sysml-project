#!/usr/bin/env bash
# One-time setup on a Perlmutter LOGIN node. Idempotent: every step skips if already done.
#   bash perlmutter/setup.sh            # envs: uv + client, vLLM server, PostgreSQL
#   bash perlmutter/setup.sh --model    # also download $AGENTSQL_VLLM_MODEL (~65 GB for Qwen3-32B; run in tmux)
set -euo pipefail
cd "$(dirname "$0")/.."
source perlmutter/env.sh
mkdir -p logs   # Slurm writes job output to logs/ (it fails silently if the folder is missing)

echo "== 1. uv (tools venv) and our client env (Python 3.12 via uv)"
if [ ! -x "$AGENTSQL_TOOLS_ENV/bin/uv" ]; then
  module load "$AGENTSQL_PY_MODULE"
  python -m venv "$AGENTSQL_TOOLS_ENV"
  "$AGENTSQL_TOOLS_ENV/bin/pip" install -q uv
fi
uv sync -q --frozen
uv run --frozen python -c "import agentsql, psycopg, openai; print('client env ok')"

echo "== 2. vLLM server env at $AGENTSQL_VLLM_ENV (vllm 0.33.0, the version dbkv ran Qwen3-32B with)"
if [ ! -x "$AGENTSQL_VLLM_ENV/bin/vllm" ]; then
  module load "$AGENTSQL_PY_MODULE"
  python -m venv "$AGENTSQL_VLLM_ENV"
  "$AGENTSQL_VLLM_ENV/bin/pip" install -q --upgrade pip
  "$AGENTSQL_VLLM_ENV/bin/pip" install -q vllm==0.33.0
fi
"$AGENTSQL_VLLM_ENV/bin/python" -c "import vllm, torch; print('vllm', vllm.__version__, '| torch', torch.__version__)"

echo "== 3. PostgreSQL 16 from conda-forge at $AGENTSQL_PG_ENV"
if [ ! -x "$AGENTSQL_PG_ENV/bin/pg_ctl" ]; then
  module load conda
  conda create -y -q -p "$AGENTSQL_PG_ENV" -c conda-forge "postgresql=16"
fi
"$AGENTSQL_PG_ENV/bin/postgres" --version

if [[ ${1:-} == --model ]]; then
  echo "== 4. Download $AGENTSQL_VLLM_MODEL to $HF_HOME"
  "$AGENTSQL_VLLM_ENV/bin/hf" download "$AGENTSQL_VLLM_MODEL" --exclude "*.pth"
fi
echo "== setup done. Next: sbatch perlmutter/load.sbatch"
