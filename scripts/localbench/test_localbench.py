"""Offline checks, including the actual action translation and score paths."""

import json
from types import SimpleNamespace
import pytest
import runner
from bridge import translate
from later import later
from report import render
from tasks import cases


@pytest.fixture
def browser():
    with runner.sync_playwright() as pw, runner.chrome(pw) as web:
        yield web


def test_seeds(browser):
    assert cases(17) == cases(17) and cases(17) != cases(45)
    for seed in [17, 45]:
        runner.check(browser, cases(seed))
    assert later(17) == later(17) and later(17) != later(45)
    runner.check(browser, later(17))


def test_exact_text_and_immutable_submit(browser):
    task = cases(17)["document"]
    page = runner.workspace(browser, task)
    try:
        page.locator("#entry").focus()
        for tool, args in [
            ("press_keys", dict(keys="ctrl+a")),
            ("type_text", dict(text="Blue / Green / Blue")),
        ]:
            for action in translate(tool, args, (1024, 680)):
                runner.dispatch(page, action)
        assert not runner.score(page, task)
        page.locator("#save").click()
        assert runner.score(page, task)
        assert page.locator("button").count() == 0
    finally:
        page.context.close()


def test_bounded_and_isolated(browser, monkeypatch):
    def factory(name):
        return SimpleNamespace(
            predict=lambda *args: ("wait", ["WAIT"]), tokens=0, close=lambda: None
        )

    monkeypatch.setattr(runner, "agent_for", factory)
    before = len(browser.contexts)
    row = runner.trial(browser, cases(11)["files"], "idle", 2)
    assert not row["success"] and not row["done"] and row["steps"] == 2
    assert row["tokens"] is None and len(browser.contexts) == before


def test_reference_cli(monkeypatch):
    from baseline import Claude
    from PIL import Image
    import io

    data = io.BytesIO()
    Image.new("RGB", (30, 30)).save(data, "PNG")

    def reply(command, **kwargs):
        assert command[command.index("--tools") + 1] == ""
        result = dict(
            type="result",
            usage=dict(input_tokens=8, output_tokens=4, cache_read_input_tokens=2),
            result='{"tool":"done"}',
            modelUsage={"model-a": {}},
        )
        return SimpleNamespace(
            returncode=0, stdout=json.dumps(result) + '\n{"type":"system"}'
        )

    monkeypatch.setattr("baseline.subprocess.run", reply)
    cli = Claude("sonnet")
    assert cli.predict("done", {"screenshot": data.getvalue()})[1] == ["DONE"]
    assert cli.tokens == 14 and cli.actual == {"model-a"}


def test_report_rejects_incomplete_and_escapes(tmp_path):
    task = "popup"
    cfg = dict(agents=["a"], tasks=[task], seed=1, steps=2, browser="test")
    (tmp_path / "config.json").write_text(json.dumps(cfg))
    path = tmp_path / "results.json"
    for bad in [{}, {task: {"a": {"error": "timeout"}}}]:
        path.write_text(json.dumps(bad))
        with pytest.raises(ValueError):
            render(tmp_path)
    row = dict(
        success=True, steps=2, seconds=0.5, tokens=None, done=False, trace=["<script>"]
    )
    path.write_text(json.dumps({task: {"a": row}}))
    html = render(tmp_path)
    assert (
        "<script>" not in html and "Incomplete" in html and "Step limit reached" in html
    )


def test_note_survives_view_change(monkeypatch):
    from baseline import Claude
    from PIL import Image
    import io

    data = io.BytesIO()
    Image.new("RGB", (30, 30)).save(data, "PNG")
    prompts = []

    def reply(command, **kwargs):
        prompts.append(json.loads(kwargs["input"])["message"]["content"][0]["text"])
        assert '"note"' in command[command.index("--system-prompt") + 1]
        result = dict(
            type="result",
            usage={},
            result='{"tool":"click","args":{"x":1,"y":1},"note":"Ticket 42"}',
        )
        return SimpleNamespace(returncode=0, stdout=json.dumps(result))

    monkeypatch.setattr("baseline.subprocess.run", reply)
    ref = Claude("sonnet", notes=True)
    for _ in range(2):
        ref.predict("two screens", {"screenshot": data.getvalue()})
    assert "Ticket 42" not in prompts[0] and "Ticket 42" in prompts[1]


def test_wrong_send_and_reload(browser):
    task = cases(91)["dictation"]
    page = runner.workspace(browser, task)
    try:
        page.locator("#entry").fill(task.expected.removeprefix("save:"))
        page.locator("#send").click()
        assert not runner.score(page, task)
    finally:
        page.context.close()
    page = runner.workspace(browser, task)
    try:
        assert page.locator("#entry").input_value() == ""
        assert page.evaluate("window.events") == []
    finally:
        page.context.close()


def test_hundred_is_balanced():
    from collections import Counter

    tasks = runner.hundred(17)
    assert tasks == runner.hundred(17) and tasks != runner.hundred(18)
    assert len(tasks) == 100 and len({(t.goal, t.body) for t in tasks.values()}) == 100
    families = Counter(k.split("-")[0] for k in tasks)
    assert len(families) == 10 and set(families.values()) == {10}
    assert all(t.body.count('id="entry"') <= 1 for t in tasks.values())


def test_word_shortcut(browser):
    page = runner.workspace(browser, cases(17)["document"])
    try:
        page.locator("#entry").focus()
        page.locator("#entry").evaluate(
            "e=>e.setSelectionRange(e.value.length,e.value.length)"
        )
        for action in translate("press_keys", {"keys": "ctrl+shift+left"}, (1024, 680)):
            runner.dispatch(page, action)
        page.keyboard.insert_text("Rose")
        assert page.locator("#entry").input_value() == "Blue / Blue / Rose"
    finally:
        page.context.close()


def test_combine(tmp_path):
    from compare import combined, summary

    a, b = tmp_path / "a", tmp_path / "b"
    for path in (a, b):
        path.mkdir()
        (path / "config.json").write_text(
            json.dumps(dict(agents=[path.name], tasks=["t"], seed=17))
        )
        row = dict(success=path == a, done=True, seconds=1.2, steps=2, tokens=123)
        (path / "results.json").write_text(json.dumps({"t": {path.name: row}}))
    spec, rows = combined([a, b])
    assert summary(spec, rows)["agents"]["a"]["passed"] == 1
    assert summary(spec, rows)["agents"]["b"]["missed"] == ["t"]
    assert summary(spec, rows)["agents"]["a"]["cost"] is None
    rows["t"]["a"]["cost"] = 0.25
    assert summary(spec, rows)["agents"]["a"]["cost"] == 0.25
    with pytest.raises(ValueError):
        combined([a, a])
    (b / "config.json").write_text(json.dumps(dict(agents=["b"], tasks=["t"], seed=42)))
    with pytest.raises(ValueError):
        combined([a, b])


def test_planner_queue(monkeypatch):
    from planner import Planner
    import io
    from PIL import Image

    buf = io.BytesIO()
    Image.new("RGB", (40, 40)).save(buf, "PNG")
    obs = {"screenshot": buf.getvalue()}
    agent = Planner("codex", "test")
    monkeypatch.setattr(
        agent,
        "gpt",
        lambda *_: json.dumps(
            {"actions": [{"tool": "click", "args": {"x": 3, "y": 4}}, {"tool": "done"}]}
        ),
    )
    assert agent.predict("test", obs)[1][0]["action_type"] == "CLICK"
    assert agent.predict("test", obs)[1] == ["DONE"]
    assert agent.calls == 1
    monkeypatch.setattr(
        agent,
        "gpt",
        lambda *_: json.dumps(
            {"actions": [{"tool": "click", "args": {"x": 3000, "y": 4}}]}
        ),
    )
    assert agent.predict("test", obs)[1] == ["WAIT"]


def test_replay_preserves_live_score(tmp_path):
    from replay import audit
    import hashlib
    import sys

    if sys.platform != "darwin":
        pytest.skip("macOS word movement")
    tasks = runner.hundred(17)
    task = tasks["document-01"]
    with runner.sync_playwright() as pw, runner.chrome(pw) as b:
        version = b.version
        page = runner.workspace(b, task)

        def center(key):
            box = page.locator("#" + key).bounding_box()
            return {
                "x": box["x"] + box["width"] * 0.8,
                "y": box["y"] + box["height"] / 2,
            }

        steps = [
            translate(tool, args, (1024, 680))
            for tool, args in [
                ("click", center("entry")),
                ("press_keys", {"keys": "end"}),
                ("press_keys", {"keys": "ctrl+shift+left"}),
                ("type_text", {"text": "Orange"}),
                ("click", center("save")),
            ]
        ]
        page.context.close()
    config = dict(
        seed=17,
        browser=version,
        fixture=hashlib.sha256((runner.HTML + repr(tasks)).encode()).hexdigest(),
    )
    (tmp_path / "config.json").write_text(json.dumps(config))
    results = tmp_path / "results.json"
    data = {
        "document-01": {
            "fixture": dict(trace=steps, outcome=["save:Orange"], success=False)
        }
    }
    results.write_text(json.dumps(data))
    replay = audit(tmp_path)
    assert not replay[0]["replay_1"] and replay[0]["replay_2"]
    assert json.loads(results.read_text()) == data
