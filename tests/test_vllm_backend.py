"""The vllm backend: request shape (Qwen3 non-thinking, sampling) and tool-call parsing, no server needed."""

from types import SimpleNamespace as NS

from agentsql.agent import TOOLS
from agentsql.llm import OpenAIBackend, make_backend


def _fake_response(tool_name: str, args: str):
    call = NS(id="call_1", function=NS(name=tool_name, arguments=args))
    msg = NS(content=None, tool_calls=[call],
             model_dump=lambda exclude_none=True: {"role": "assistant", "tool_calls": []})
    return NS(choices=[NS(message=msg, finish_reason="tool_calls")],
              usage=NS(prompt_tokens=11, completion_tokens=7))


def test_vllm_backend_request_and_parse(monkeypatch):
    monkeypatch.setenv("AGENTSQL_VLLM_URL", "http://127.0.0.1:9999/v1")
    b = make_backend("vllm", "Qwen/Qwen3-32B")
    assert isinstance(b, OpenAIBackend)
    assert str(b.client.base_url).startswith("http://127.0.0.1:9999/v1")

    sent = {}

    def create(**kw):
        sent.update(kw)
        return _fake_response("run_sql", '{"sql": "SELECT 1"}')

    b.client.chat.completions.create = create
    conv = b.new_conversation("system", "question", TOOLS)
    turn = conv.step()

    assert sent["model"] == "Qwen/Qwen3-32B"
    assert sent["extra_body"]["chat_template_kwargs"] == {"enable_thinking": False}
    assert sent["temperature"] == 0.7 and sent["top_p"] == 0.8 and sent["extra_body"]["top_k"] == 20
    assert {t["function"]["name"] for t in sent["tools"]} >= {"run_sql", "final_answer"}
    assert [(c.name, c.input) for c in turn.tool_calls] == [("run_sql", {"sql": "SELECT 1"})]
    assert (turn.input_tokens, turn.output_tokens) == (11, 7)


def test_openai_backend_unchanged_without_extra(monkeypatch):
    monkeypatch.setenv("OPENAI_API_KEY", "test")
    b = make_backend("openai", "gpt-x")
    sent = {}
    b.client.chat.completions.create = lambda **kw: sent.update(kw) or _fake_response("final_answer", '{"answer": "x"}')
    b.new_conversation("s", "u", TOOLS).step()
    assert "extra_body" not in sent and "temperature" not in sent
