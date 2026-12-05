# W3 vanilla baseline: Qwen3-8B, no cache

Qwen3-8B by itself on the 1,000-question W3 router pilot. The run uses the frozen DuckDB agent with no SQL cache, catalog, router, few-shot examples or suffix decoding.

**Result: 140 / 1,000 correct (14.0%).** 983 of the 1,000 questions got an answer. For comparison, MadBonzz's random-routing arm got 124 / 1,000 (12.4%), and that arm had a SQL cache and catalog (job 62253158).

## Setup

| | |
|---|---|
| Job | 62674939, nid001177, 1× A100-40GB (`gpu&hbm40g`), shared QOS, 32 CPUs, about 57 GB RAM |
| Agent | `harness/agent_duckdb/{run_w,tools_duckdb}.py` from KilroyHere/dbkv@`defc2fa98b60b9da750791ed86fccd55de9974ba`, unmodified (sha256 checked in the job). Up to 15 replies, 1,024 tokens per reply, temperature 0, thinking off, 60 s SQL timeout, graded on canonical gold rows |
| Driver | `driver.py` calls the agent's own `run_task()` with the settings `run_w.main()` builds (concurrency 8). It also saves each task as soon as it finishes and can resume after a crash. No restart was needed: the run finished in 1 attempt with 0 exceptions |
| Briefs | `brief_{tpch,tpcds}_compact.txt` from `ap2568/dbkv-data/w3`, one per benchmark in the system prompt. This matches MadBonzz's `run_agents.py` (`brief_by_bench`) |
| Questions | first 1,000 of `team19/shared/w3-router-pilot-1k/pilot-shared.jsonl` (`SHA256SUMS` OK): 239 TPC-H SF10, 271 TPC-H SF100, 490 TPC-DS SF10 |
| Model | Qwen/Qwen3-8B @ `b968826d9c46dd6066d109eabc6255188de91218` (MadBonzz's recorded snapshot) |
| Server | vLLM 0.33.0 with `--max-model-len 32768 --gpu-memory-utilization 0.90 --seed 0 --enable-prefix-caching --enable-per-request-metrics --enable-prompt-tokens-details --enable-auto-tool-choice --tool-call-parser hermes --no-async-scheduling`. These are MadBonzz's `run_node.sbatch` flags without `--speculative-config` |
| Smoke test | first 20 questions: 20 / 20 answered, then all 1,000 run from scratch |

## Results

Correct means the agent gave a final `sql` answer and it matched the gold rows. Unanswered questions count as wrong. No question was correct through the harness's fallback grading of the last successful query alone.

| Database | Questions | Answered | Correct | Accuracy | Random arm 62253158 |
|---|---:|---:|---:|---:|---:|
| TPC-H SF10 | 239 | 239 | 77 | **32.2%** | 31.0% |
| TPC-H SF100 | 271 | 271 | 42 | **15.5%** | 12.2% |
| TPC-DS SF10 | 490 | 473 | 21 | **4.3%** | 3.5% |
| **All** | **1,000** | **983** | **140** | **14.0%** | 12.4% |

* The 17 unanswered questions, all TPC-DS, ended with `no_sql`: the 15th reply still had no SQL block. 335 questions used all 15 replies.
* **Timeouts:** 18 of 1,712 agent `execute_sql` calls hit the 60 s limit. Only 5 questions had any timeout, all TPC-DS SF10, and none of those 5 were correct. When grading re-ran the final answers, 3 more queries timed out.
* **Time per question:** median 17.4 s, p90 48.5 s. Timing starts when the question gets an agent slot (concurrency 8). The full run took 60.6 min and the whole job 65 min.
* **Cost:** 1:05:05 on 1 of 4 GPUs (shared QOS) is about 0.27 node-hours. `iris` moved from 8.2 to 8.3 node-hours charged on m4999_g.

## Compared with MadBonzz's random arm (job 62253158)

| | Random arm correct | Random arm wrong |
|---|---:|---:|
| **Vanilla correct** | 79 | 61 |
| **Vanilla wrong** | 45 | 815 |

The vanilla run got 61 questions right that the random arm got wrong. The random arm got 45 right that the vanilla run got wrong. So the two runs disagree on 106 questions, even though their totals differ by only 16.

The two runs also differ in several ways besides the cache:

1. **SQL timeout:** MadBonzz's `run_agents.py` sets the agent SQL timeout to 90 s (`W3_AGENT_SQL_TIMEOUT_S`); this run uses the agent's own 60 s.
2. **Hardware and pacing:** they ran 4 GPUs with arrivals paced at 60 per minute; this run used 1 GPU with a closed loop of 8 concurrent questions.
3. **Unanswered questions:** in their run, 54 questions went unanswered because of context-length errors, drain cancellations and exceptions. This run had 17 unanswered.

The cache and catalog setup does not raise accuracy over the plain model on this pilot.

## Files

`job.sbatch` (the submitted job), `driver.py`, `analyze.py`, and `per_question.csv` with columns qid, pos (stream position), database, template, answered, correct, status, turns, sql_calls, sql_timeouts, any_timeout, tool_timeouts, grading_error, task_s, harness_correct, final_sql. The raw logs and traces stay in `$SCRATCH/w3-vanilla/runs/62674939/`.
