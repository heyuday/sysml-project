# Running agent-sql-bench on Perlmutter (local Qwen3-32B)

The same experiment as our Haiku runs (TPC-H SF 10 in PostgreSQL 16, 4 agents, shared result cache), but the agents are **Qwen3-32B served by vLLM** on one full GPU node (4 × A100-40GB, tensor parallel 4). The node setup follows [KilroyHere/dbkv](https://github.com/KilroyHere/dbkv) (`docs/PERLMUTTER.md`, `slurm/node_lib.sh`): same GPU constraint, vLLM version, server flags and cache paths.

| Piece | Where |
|---|---|
| Our client env (Python 3.12, via uv) | repo `.venv` |
| vLLM 0.33.0 server env | `$SCRATCH/envs/agentsql-vllm` |
| PostgreSQL 16 (conda-forge, no root) | `$SCRATCH/envs/agentsql-pg`, data in `$SCRATCH/agentsql/pgdata` |
| Model weights | `$SCRATCH/huggingface` (Qwen3-32B, ~65 GB) |
| Job output | `logs/<job>-<id>.out`; results in `results/perlmutter-qwen32b/` |

## Steps

Run from the repo root, after cloning it onto Perlmutter (`$SCRATCH` is fine).

```bash
bash perlmutter/setup.sh --model      # login node, in tmux: envs + Postgres + model download (~20-40 min)
sbatch perlmutter/load.sbatch         # CPU job: Postgres cluster, shop seed, TPC-H SF 10, reference timings (~30 min)
sbatch --time=00:45:00 perlmutter/run.sbatch smoke timings      # GPU smoke test: must print SMOKE PASS
sbatch perlmutter/run.sbatch sweep:q10_returned_customer sweep:q5_nation_revenue \
       concurrent:q10_returned_customer concurrent:q5_nation_revenue          # main run (~2-3 h)
uv run python -m agentsql.aggregate results/perlmutter-qwen32b/<sweep dir>     # re-print a table
```

## Rules

- **One job at a time** uses the Postgres data dir (`pg_up` refuses if another running job owns it).
- GPU jobs always use `--constraint=gpu&hbm40g`: plain `gpu` can land on 80 GB nodes.
- Cost: a full GPU node is **1 node-hour per hour** of `m4999_g` (45 node-h cap per user; check with `iris`). The plan above is about 4–5 node-hours.
- Caches live on `$SCRATCH` (see `env.sh`): `$HOME` can't lock files from compute nodes.
- The `vllm` backend uses Qwen3 in non-thinking mode with Qwen's recommended sampling (temperature 0.7, top_p 0.8, top_k 20), so repetitions vary like an API model's.
