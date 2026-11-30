"""An agent does not re-execute SQL that already hit the statement timeout."""
import psycopg

from agentsql.agent import Agent, EventLog
from agentsql.tasks import Task


class TimeoutCache:
    def __init__(self):
        self.calls = []

    def run_sql(self, sql):
        self.calls.append(sql)
        raise psycopg.errors.QueryCanceled("canceling statement due to statement timeout")


def test_timed_out_sql_is_not_run_again(tmp_path):
    cache = TimeoutCache()
    task = Task("t", ("q",), "SELECT 1", ())
    agent = Agent(0, task, "q", "1", backend=None, cache=cache, log=EventLog(tmp_path / "log.jsonl"))
    slow = "SELECT pg_sleep(999)"

    text, err = agent._tool(1, "run_sql", {"sql": slow})
    assert err and "statement timeout" in text and cache.calls == [slow]

    text, err = agent._tool(2, "run_sql", {"sql": "  " + slow + "\n"})  # same text, other whitespace
    assert err and "not run again" in text and cache.calls == [slow]  # not executed

    agent._tool(3, "run_sql", {"sql": "SELECT 2"})  # a different query still runs
    assert cache.calls == [slow, "SELECT 2"]
