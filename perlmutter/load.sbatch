#!/bin/bash
# CPU job: create the Postgres cluster, seed `shop`, load TPC-H SF 10 into `tpch`, time the reference queries.
# Submit from the repo root:  sbatch perlmutter/load.sbatch      (~15-30 min; idempotent: a loaded SF 10 is skipped)
#SBATCH --job-name=agentsql_load
#SBATCH --account=m4999
#SBATCH --constraint=cpu
#SBATCH --qos=shared
#SBATCH --nodes=1
#SBATCH --ntasks=1
#SBATCH --cpus-per-task=32
#SBATCH --time=01:00:00
#SBATCH --output=logs/%x-%j.out
set -euo pipefail
source perlmutter/env.sh
source perlmutter/pg.sh
OUT=${OUT:-results/perlmutter-qwen32b}; mkdir -p "$OUT"
trap pg_down EXIT

export PGPASSWORD=bench   # host connections use password auth (bench/bench, as everywhere else)
pg_init
# Bulk-load settings for this job only (the data can be regenerated; pg_down does a clean shutdown + sync).
pg_up -c fsync=off -c full_page_writes=off -c synchronous_commit=off -c maintenance_work_mem=4GB -c max_wal_size=32GB
if ! psql -h 127.0.0.1 -p 55440 -U bench -d postgres -tAc "SELECT 1 FROM pg_database WHERE datname='shop'" | grep -q 1; then
  createdb -h 127.0.0.1 -p 55440 -U bench shop
  psql -h 127.0.0.1 -p 55440 -U bench -d shop -q -f db/seed.sql
fi
{ echo "date: $(date -u +%FT%TZ)"; echo "host: $(hostname)"; lscpu | grep -E 'Model name|^CPU\(s\)'; free -g | head -2
  postgres --version; } > "$OUT/machine_load.txt"
uv run --frozen python scripts/load_tpch.py --sf 10 2>&1 | tee "$OUT/load.txt"
pg_down
# Reference timings again under the normal (durable) settings the agent runs use.
pg_up
uv run --frozen python scripts/load_tpch.py --time-only 2>&1 | tee "$OUT/reference_timings_cpu_node.txt"
uv run --frozen pytest -q 2>&1 | tail -3
