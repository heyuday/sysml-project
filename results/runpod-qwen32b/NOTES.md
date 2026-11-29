# Qwen3-32B on RunPod (head start while Perlmutter job 62242323 waited in the queue)

Same experiment as `perlmutter/run.sbatch` (same repo commit 30a27f2, same steps, tasks, arms and reps:
timings, then per task `sweep:` (sequential, direct vs aware, 5 reps) and `concurrent:` (parallel + staggered 3 s,
direct / aware / aware-live, 3 reps)), run on one RunPod pod instead of a Perlmutter GPU node.

| | RunPod (this folder) | Perlmutter (`perlmutter/run.sbatch`) |
|---|---|---|
| GPU | 1 x A100-SXM4-80GB (driver 595.112.07, CUDA 13.2) | 4 x A100-SXM4-40GB |
| vLLM | 0.33.0, torch 2.14.0+cu130 | same |
| vLLM flags | `--tensor-parallel-size 1 --gpu-memory-utilization 0.95 --max-model-len 16384` | TP 4, util 0.9, max len 32768 |
| KV cache | 52,208 tokens | 305,328 tokens |
| other vLLM flags | `--enable-prefix-caching --seed 0 --enable-auto-tool-choice --tool-call-parser hermes` | same |
| CPU / RAM for Postgres + agents | 16 vCPU (pod limit; `machine.txt` shows the host's 128 CPUs / 2 TB), AMD EPYC 7742 | 128 CPUs, EPYC 7763 |
| PostgreSQL | 16.15 (Ubuntu apt, via `scripts/setup_cloud.sh`), default settings, port 55440 | 16.16 (conda-forge) |
| model | Qwen/Qwen3-32B snapshot 9216db5 (non-thinking, temp 0.7 / top_p 0.8 / top_k 20) | same |

- Largest single agent call seen so far: 3.6k tokens (Qwen smoke), 5.5k (Haiku batch 2), so the 16k limit is not binding.
- Pod: `taohf8qpsz5y6r`, secure cloud, US-MD-1, $2.19/h. Scripts and setup log in `pod/`.
- The first vLLM start failed (`FileNotFoundError: 'ninja'`): `pod_run.sh` called the venv's `vllm` without the venv's
  `bin/` on PATH (run.sbatch activates the venv). Fixed by putting the venv on PATH for `vllm serve` only; `pod/pod_run.sh`
  is the fixed version. No agent run had started.
- Reference timings: `reference_timings_cpu_only.txt` (before vLLM) and `reference_timings_gpu_node.txt` (vLLM loaded,
  idle) are close to Perlmutter's CPU node (Q10 ~6 s, Q5 ~7 s, Q9 ~20 s).
- No smoke step: the Perlmutter smoke run (job 62110357, `../perlmutter-qwen32b/smoke/`) already checked the pipeline.
