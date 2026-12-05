"""Resumable driver for the frozen W3 DuckDB agent (dbkv defc2fa, harness/agent_duckdb/run_w.py), vanilla arm.

It calls the agent's own run_task() unchanged, with the settings run_w.main() would build for
  --max-turns 15 --max-tokens 1024 --concurrency 8 --brief-map tpch=...,tpcds=...
(no SQL cache, no catalog, no router, no few-shot; the briefs are placed in the system prompt exactly as
run_w.py / MadBonzz's run_agents.py do it: one compact brief per benchmark keyed by task["bench"]).

The only differences from run_w.main() are bookkeeping, not agent behaviour:
  * each finished task / turn is appended to tasks.jsonl / turns.jsonl as soon as it is produced (tagged with
    the driver attempt id), so a crash or OOM kill loses only the in-flight questions;
  * on restart, questions already in tasks.jsonl are skipped (resume);
  * an exception escaping run_task (e.g. the vLLM server went away) is logged and the question is left
    unrecorded, so the next attempt reruns it from scratch.
"""
import argparse, asyncio, json, os, sys, time, types, uuid

import aiohttp


class Sink(list):
    def __init__(self, path, run):
        super().__init__()
        self.f, self.run = open(path, "a"), run

    def append(self, row):
        row = dict(row, attempt=self.run)
        super().append(row)
        self.f.write(json.dumps(row) + "\n")
        self.f.flush()


async def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--agent-dir", required=True)
    ap.add_argument("--stream", required=True)
    ap.add_argument("--n", type=int, required=True)
    ap.add_argument("--brief-dir", required=True)
    ap.add_argument("--url", default="http://127.0.0.1:8000")
    ap.add_argument("--concurrency", type=int, default=8)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    sys.path.insert(0, os.path.abspath(args.agent_dir))
    import run_w as agent

    os.makedirs(args.out, exist_ok=True)
    stream = [json.loads(l) for l in open(args.stream) if l.strip()][: args.n]
    assert len(stream) == args.n
    briefs = {b: open(os.path.join(args.brief_dir, f"brief_{b}_compact.txt")).read().strip()
              for b in sorted({t["bench"] for t in stream})}
    a = types.SimpleNamespace(url=args.url, model="Qwen/Qwen3-8B", max_turns=15, max_tokens=1024,
                              concurrency=args.concurrency, brief="none", brief_text="",
                              brief_by_bench=briefs, brief_name="map:" + ",".join(sorted(briefs)))
    tasks_path = os.path.join(args.out, "tasks.jsonl")
    done = set()
    if os.path.exists(tasks_path):
        done = {json.loads(l)["qid"] for l in open(tasks_path) if l.strip()}
    todo = [t for t in stream if t["qid"] not in done]
    run = uuid.uuid4().hex[:8]
    cfg = dict(attempt=run, n=args.n, already_done=len(done), todo=len(todo), url=a.url, model=a.model,
               max_turns=a.max_turns, max_tokens=a.max_tokens, concurrency=a.concurrency,
               brief_map_chars={b: len(t) for b, t in briefs.items()},
               sql_timeout_s=agent.tools.TIMEOUT_S, started=time.time())
    with open(os.path.join(args.out, "attempts.jsonl"), "a") as f:
        f.write(json.dumps(cfg) + "\n")
    print("driver", json.dumps(cfg), flush=True)
    turns_out = Sink(os.path.join(args.out, "turns.jsonl"), run)
    tasks_out = Sink(tasks_path, run)
    sem = asyncio.Semaphore(a.concurrency)
    failures = []

    async def guarded(task):
        try:
            await agent.run_task(http, a, task, sem, turns_out, tasks_out)
        except Exception as e:  # noqa: BLE001
            failures.append(task["qid"])
            print(f"EXCEPTION {task['qid']} {type(e).__name__}: {str(e)[:200]}", flush=True)

    t = time.monotonic()
    async with aiohttp.ClientSession(connector=aiohttp.TCPConnector(limit=0, force_close=True),
                                     timeout=aiohttp.ClientTimeout(total=None, sock_read=900)) as http:
        await asyncio.gather(*[guarded(task) for task in todo])
    print(f"driver done: {len(tasks_out)} tasks this attempt, {len(failures)} exceptions, "
          f"{time.monotonic() - t:.0f} s", flush=True)
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    asyncio.run(main())
