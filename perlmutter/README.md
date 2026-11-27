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
sbatch --time=01:30:00 perlmutter/run.sbatch smoke timings pilot:q10_returned_customer pilot:q9_green_profit
```

The last line is the **pilot** (about 1–1.5 node-hours): one GPU job that
1. runs the smoke test (4 aware agents on Q10 and Q5; it must print `SMOKE PASS`, or the job skips everything after it),
2. times the reference queries on the GPU node,
3. runs a small comparison on Q10 (a ~4 s query) and Q9 (the heaviest, ~20 s), 2 reps each: agents one after another (no cache vs aware), and staggered 3 s apart (no cache vs aware-live). 16 runs in `results/perlmutter-qwen32b/pilot/`.

Main runs, after the pilot looks right: the **same 7 tasks and reps as Haiku batch 2** ([`results/tpch-sf10-b2/`](../results/tpch-sf10-b2/)), cheapest query first, so a job cut short still leaves complete tasks. Two jobs, because one would be long; Slurm bills only the time actually used.

```bash
T="q11_german_stock_part q2_min_cost_supplier q10_returned_customer q15_top_supplier q5_nation_revenue q3_shipping_priority q9_green_profit"
sbatch --time=04:00:00 perlmutter/run.sbatch $(for t in $T; do echo sweep:$t; done)        # sequential: 7 tasks x 2 arms x 5 reps = 70 runs
sbatch --time=05:00:00 --dependency=singleton --job-name=agentsql_gpu \
       perlmutter/run.sbatch $(for t in $T; do echo concurrent:$t; done)                   # 7 tasks x 2 schedules x 3 arms x 3 reps = 126 runs
uv run python -m agentsql.aggregate results/perlmutter-qwen32b/<sweep dir>                  # re-print a table
```

`--dependency=singleton` makes the second job wait until the first one ends: both use the same Postgres data dir. Estimate: Haiku took about 1.5 h of run time for these 196 runs; a local 32B model is slower per call, so expect roughly 3–4.5 h in total (3–4.5 node-hours).

## Rules

- **One job at a time** uses the Postgres data dir (`pg_up` refuses if another running job owns it).
- GPU jobs always use `--constraint=gpu&hbm40g`: plain `gpu` can land on 80 GB nodes.
- Cost: a full GPU node is **1 node-hour per hour** of `m4999_g` (45 node-h cap per user; check with `iris`). The plan above is about 4–6 node-hours.
- Caches live on `$SCRATCH` (see `env.sh`): `$HOME` can't lock files from compute nodes.
- The `vllm` backend uses Qwen3 in non-thinking mode with Qwen's recommended sampling (temperature 0.7, top_p 0.8, top_k 20), so repetitions vary like an API model's.
