"""Summarize a w3-vanilla run: per-question CSV + summary.json (+ comparison with MadBonzz random arm 62253158).

usage: python analyze.py RUN_DIR
correct = answered (final ```sql``` reply) AND the frozen harness graded it correct; a question that never
finished, errored, or only had a fallback (last successful execute_sql) counts as wrong.
"""
import csv, json, statistics, sys
from collections import Counter, defaultdict
from pathlib import Path

run = Path(sys.argv[1])
full = run / "full"
STREAM = "/global/cfs/cdirs/m4999/team19/shared/w3-router-pilot-1k/pilot-shared.jsonl"
PAIRED = Path("/pscratch/sd/u/ut25/w3-vanilla/src/madbonzz/artifacts/w3-router-20261129-1k60/tables/paired-questions.csv")

stream = [json.loads(l) for l in open(STREAM) if l.strip()][:1000]
tasks = {}
for l in open(full / "tasks.jsonl"):
    r = json.loads(l)
    tasks[r["qid"]] = r  # resume never re-records a finished qid; last wins defensively
turns = defaultdict(list)
for l in open(full / "turns.jsonl"):
    r = json.loads(l)
    turns[(r["qid"], r.get("attempt"))].append(r)


def pct(xs, q):
    xs = sorted(xs)
    return xs[min(len(xs) - 1, int(q * (len(xs) - 1) + 0.5))] if xs else None


rows = []
for t in stream:
    r = tasks.get(t["qid"])
    tr = turns.get((t["qid"], r.get("attempt"))) if r else []
    tools = [c for x in (tr or []) for c in x.get("tools", [])]
    sql_calls = [c for c in tools if c["name"] == "execute_sql"]
    sql_to = sum(c["error"] == "timeout" for c in sql_calls)
    tool_to = sum(c["error"] == "timeout" for c in tools)
    answered = bool(r and r["status"] == "answered")
    rows.append(dict(
        qid=t["qid"], pos=t["pos"], database=t["tenant"], template=t["template_id"],
        answered=answered, correct=bool(answered and r["correct"]),
        status=r["status"] if r else "not_run", turns=r["turns"] if r else 0,
        sql_calls=len(sql_calls), sql_timeouts=sql_to, any_timeout=tool_to > 0, tool_timeouts=tool_to,
        grading_error=(r or {}).get("pred_error") or "", task_s=r["task_s"] if r else "",
        harness_correct=bool(r and r["correct"]),
        final_sql=(r["pred_sql"] if answered else "") or "",
    ))

with open(run / "per_question.csv", "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=list(rows[0]))
    w.writeheader(); w.writerows(rows)

n = len(rows)
fin = [r for r in rows if r["status"] != "not_run"]
times = [r["task_s"] for r in fin]
by_db = {}
for db in ("tpch_sf10", "tpch_sf100", "tpcds_sf10"):
    rs = [r for r in rows if r["database"] == db]
    by_db[db] = dict(n=len(rs), answered=sum(r["answered"] for r in rs), correct=sum(r["correct"] for r in rs),
                     accuracy_pct=round(100 * sum(r["correct"] for r in rs) / len(rs), 1))
s = dict(
    questions=n, finished=len(fin), answered=sum(r["answered"] for r in rows), correct=sum(r["correct"] for r in rows),
    accuracy_pct=round(100 * sum(r["correct"] for r in rows) / n, 1),
    harness_correct_incl_fallback=sum(r["harness_correct"] for r in rows),
    status=Counter(r["status"] for r in rows), by_db=by_db,
    sql_calls=sum(r["sql_calls"] for r in rows), sql_timeouts_60s=sum(r["sql_timeouts"] for r in rows),
    tool_timeouts_all_tools=sum(r["tool_timeouts"] for r in rows),
    tasks_with_any_timeout=sum(r["any_timeout"] for r in rows),
    grading_timeouts=sum(r["grading_error"] == "timeout" for r in rows),
    task_s_median=round(statistics.median(times), 1) if times else None,
    task_s_p90=round(pct(times, 0.9), 1) if times else None,
    turns_mean=round(statistics.mean(r["turns"] for r in fin), 2) if fin else None,
)
if PAIRED.exists():
    mb = {r["qid"]: r["random_correct"] == "True" for r in csv.DictReader(open(PAIRED))}
    ours = {r["qid"]: r["correct"] for r in rows}
    s["vs_madbonzz_random_62253158"] = dict(
        theirs_correct=sum(mb.values()),
        both=sum(ours[q] and mb[q] for q in ours), only_vanilla=sum(ours[q] and not mb[q] for q in ours),
        only_random_arm=sum(mb[q] and not ours[q] for q in ours), neither=sum(not ours[q] and not mb[q] for q in ours))
json.dump(s, open(run / "summary.json", "w"), indent=1, default=dict)
print(json.dumps(s, indent=1, default=dict))
