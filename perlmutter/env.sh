# Source on Perlmutter (login node or inside a Slurm job):  source perlmutter/env.sh
# One place for every path. Modeled on github.com/KilroyHere/dbkv setup/env.sh.

_here=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")/.." 2>/dev/null && pwd)
export AGENTSQL_REPO=$_here; unset _here
export AGENTSQL_DATA=$SCRATCH/agentsql                 # Postgres data dir, logs, temp files
export PGDATA=$AGENTSQL_DATA/pgdata
export AGENTSQL_PG_ENV=$SCRATCH/envs/agentsql-pg       # conda env: PostgreSQL 16 (conda-forge), no root needed
export AGENTSQL_VLLM_ENV=$SCRATCH/envs/agentsql-vllm   # venv: vLLM server (Python 3.11 module, as in dbkv)
export AGENTSQL_TOOLS_ENV=$SCRATCH/envs/agentsql-tools # venv: just uv
export HF_HOME=$SCRATCH/huggingface
export AGENTSQL_VLLM_MODEL=${AGENTSQL_VLLM_MODEL:-Qwen/Qwen3-32B}
export AGENTSQL_VLLM_PORT=${AGENTSQL_VLLM_PORT:-8000}
export AGENTSQL_VLLM_URL=http://127.0.0.1:$AGENTSQL_VLLM_PORT/v1
export AGENTSQL_PY_MODULE=${AGENTSQL_PY_MODULE:-cray-python/3.11.7}   # python/3.11-24.1.0 (dbkv's) is gone from Perlmutter

# Caches on $SCRATCH: $HOME doesn't support file locking from compute nodes (errno 524),
# which breaks FlashInfer/uv/pip (dbkv jobs 60824576, 60825842).
export FLASHINFER_WORKSPACE_BASE=$SCRATCH/cache
export VLLM_CACHE_ROOT=$SCRATCH/cache/vllm
export TRITON_CACHE_DIR=$SCRATCH/cache/triton
export TORCHINDUCTOR_CACHE_DIR=$SCRATCH/cache/inductor
export XDG_CACHE_HOME=$SCRATCH/cache
export UV_CACHE_DIR=$SCRATCH/cache/uv
export PIP_CACHE_DIR=$SCRATCH/cache/pip
export UV_PYTHON_INSTALL_DIR=$SCRATCH/cache/uv-python   # uv fetches Python 3.12 for our client env
export TMPDIR=$AGENTSQL_DATA/tmp                         # not node /tmp (RAM-backed): TPC-H CSVs are GBs
mkdir -p "$SCRATCH/cache" "$AGENTSQL_DATA"/{logs,tmp} 2>/dev/null || true

export PATH=$AGENTSQL_TOOLS_ENV/bin:$AGENTSQL_PG_ENV/bin:$PATH
