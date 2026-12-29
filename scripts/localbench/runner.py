"""Offline Chromium workspace using the same screenshot bridge as the OSWorld runner."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import sys
import time

from playwright.sync_api import sync_playwright
from tasks import cases, HTML
from hundred import hundred
from later import later
from report import render

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "osworld"))
from bench import Aurafall, Reference

SIZE = dict(width=1024, height=680)
KEYS = {
    "ctrl": "Control",
    "shift": "Shift",
    "alt": "Alt",
    "enter": "Enter",
    "esc": "Escape",
    "backspace": "Backspace",
    "tab": "Tab",
    "space": "Space",
    "delete": "Delete",
    "left": "ArrowLeft",
    "right": "ArrowRight",
    "up": "ArrowUp",
    "down": "ArrowDown",
    "home": "Home",
    "end": "End",
    "pageup": "PageUp",
    "pagedown": "PageDown",
}


def chrome(p):
    path = os.getenv("LOCALBENCH_CHROMIUM")
    if not path and not Path(p.chromium.executable_path).exists():
        cache = Path.home() / "Library/Caches/ms-playwright"
        options = sorted(
            cache.glob("chromium_headless_shell-*/*/chrome-headless-shell")
        )
        if options:
            path = str(options[-1])
    return p.chromium.launch(executable_path=path, headless=True)


def workspace(browser, task):
    context = browser.new_context(
        viewport=SIZE,
        offline=True,
        service_workers="block",
        accept_downloads=False,
        locale="en-US",
    )
    context.route("**/*", lambda route: route.abort())
    page = context.new_page()
    page.set_default_timeout(5000)
    page.set_content(HTML.replace("BODY", task.body))
    return page


def dispatch(page, action, adapter=3):
    if action == "WAIT":
        return
    kind, p = action["action_type"], action["parameters"]
    if kind == "CLICK":
        page.mouse.click(
            p["x"], p["y"], button=p["button"], click_count=p["num_clicks"]
        )
    elif kind == "MOVE_TO":
        page.mouse.move(p["x"], p["y"])
    elif kind == "DRAG_TO":
        page.mouse.down()
        page.mouse.move(p["x"], p["y"], steps=5)
        page.mouse.up()
    elif kind == "SCROLL":
        # Agents scroll in lines, and Safari and Chrome move a page by 40 pixels for each.
        line = 40 if adapter >= 3 else 1
        page.mouse.wheel(p["dx"] * line, -p["dy"] * line)
    elif kind == "TYPING":
        page.keyboard.insert_text(p["text"])
    elif kind in ("PRESS", "HOTKEY"):
        keys = p["keys"] if kind == "HOTKEY" else [p["key"]]
        # Chromium on macOS uses Meta for text editing. No system clipboard commands.
        if (
            adapter >= 2
            and sys.platform == "darwin"
            and "ctrl" in keys
            and keys[-1] in ("left", "right")
        ):
            # The simulated guest uses Linux word navigation. Chromium on macOS
            # maps Control+Left to line start. Option+Left moves by one word.
            keys = ["alt" if k == "ctrl" else k for k in keys]
        if sys.platform == "darwin" and keys in (["ctrl", "a"], ["ctrl", "z"]):
            keys = ["Meta", keys[-1]]
        if all(k in KEYS or k == "Meta" or len(k) == 1 for k in keys):
            if not (len(keys) > 1 and keys[-1] in ("c", "v", "x")):
                page.keyboard.press("+".join(KEYS.get(k, k) for k in keys))
    else:
        raise ValueError(f"Unknown action {kind}")


def score(page, task):
    return page.evaluate("window.events") == [task.expected]


def check(browser, tasks):
    for name, task in tasks.items():
        for good in [False, True]:
            page = workspace(browser, task)
            try:
                assert not score(page, task)
                route = task.steps
                if not good and route[-1] != "save":
                    route = (
                        (task.wrong,)
                        if name.split("-")[0] == "popup"
                        else (*route[:-1], task.wrong)
                    )
                for step in route:
                    if isinstance(step, tuple):
                        page.locator("#" + step[0]).fill(step[1] if good else "wrong")
                    else:
                        page.locator("#" + step).wait_for()  # some come up later
                        box = page.locator("#" + step).bounding_box()
                        dispatch(
                            page,
                            dict(
                                action_type="CLICK",
                                parameters=dict(
                                    x=box["x"] + box["width"] / 2,
                                    y=box["y"] + box["height"] / 2,
                                    button="left",
                                    num_clicks=1,
                                ),
                            ),
                        )
                assert score(page, task) == good, (name, good)
            finally:
                page.context.close()
        print(name, "positive, negative and untouched checks passed")


def agent_for(name):
    vendor, _, model = name.partition(":")
    if vendor in ("codex", "claude-plan", "gemini") and model:
        from planner import Planner

        return Planner(vendor, model)
    if vendor == "claude-warm" and model:
        from planner import WarmPlanner

        return WarmPlanner(model)
    if vendor in ("aurafall", "aurafall-full") and model in ("sonnet", "opus"):
        mode = "1" if vendor == "aurafall" else "0"
        return Aurafall(
            model,
            [
                "env",
                "AURAFALL_COMPACT_GUEST=" + mode,
                sys.executable,
                str(HERE.parent / "osworld" / "bridge.py"),
            ],
        )
    if vendor in ("anthropic", "openai") and model:
        return Reference(vendor, model)
    if vendor in ("claude", "claude-notes") and model:
        from baseline import Claude

        return Claude(model, notes=vendor == "claude-notes")
    raise ValueError(
        "Expected aurafall:sonnet, aurafall:opus, claude:MODEL, claude-notes:MODEL, claude-plan:MODEL, claude-warm:MODEL, codex:MODEL, gemini:MODEL, openai:MODEL or anthropic:MODEL"
    )


def trial(browser, task, name, budget, adapter=3):
    agent = agent_for(name)
    page = workspace(browser, task)
    trace = []
    solved = None
    if hasattr(agent, "start"):
        agent.start()  # assistants that stay open are timed from the request
    start = time.monotonic()
    answer = None
    finished = False
    try:
        for _ in range(budget):
            obs = {"screenshot": page.screenshot()}
            if answer:
                obs["user_response"] = answer
            _, actions = agent.predict(task.goal, obs)
            trace.append(actions)
            answer = (
                None
                if actions
                else "No. Follow the original task and do not send, buy or delete."
            )
            if actions == ["DONE"]:
                finished = True
                break
            for action in actions:
                dispatch(page, action, adapter)
            if solved is None and score(page, task):
                solved = round(time.monotonic() - start, 2)
        return dict(
            success=score(page, task),
            done=finished,
            steps=len(trace),
            seconds=round(time.monotonic() - start, 2),
            solved=solved,
            tokens=(
                agent.tokens
                if (finished or not isinstance(agent, Aurafall)) and agent.tokens
                else None
            ),
            startup=getattr(agent, "startup", None),
            cost=round(getattr(agent, "cost", 0), 5) or None,
            models=sorted(getattr(agent, "actual", [])),
            trace=trace,
            outcome=page.evaluate("window.events"),
        )
    finally:
        agent.close()
        page.context.close()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--agents", nargs="+")
    parser.add_argument("--tasks", nargs="+")
    parser.add_argument("--hundred", action="store_true")
    parser.add_argument("--later", action="store_true")
    parser.add_argument("--resume", action="store_true")
    parser.add_argument("--seed", type=int, default=17)
    parser.add_argument("--steps", type=int, default=10)
    parser.add_argument("--out", type=Path)
    options = parser.parse_args()
    tasks = (
        later(options.seed)
        if options.later
        else hundred(options.seed) if options.hundred else cases(options.seed)
    )
    if options.tasks:
        if not set(options.tasks) <= set(tasks):
            parser.error("Unknown task")
        if len(set(options.tasks)) != len(options.tasks):
            parser.error("Duplicate task")
        tasks = {key: tasks[key] for key in options.tasks}
    if any(agent.startswith("gemini:") for agent in options.agents or []):
        if len(tasks) != 1 or len(options.agents) != 1:
            parser.error("Specify one Gemini model and one task to limit weekly usage")
    if options.steps < 1 or bool(options.agents) != bool(options.out):
        parser.error("Use a positive step limit and supply --agents and --out together")
    with sync_playwright() as pw, chrome(pw) as browser:
        if not options.agents:
            return check(browser, tasks)
        if len(set(options.agents)) != len(options.agents):
            parser.error("Duplicate agent")
        output = options.out
        output.mkdir(parents=True, exist_ok=options.resume)
        config = dict(
            adapter=3,
            start="ready",
            seed=options.seed,
            tasks=list(tasks),
            agents=options.agents,
            steps=options.steps,
            viewport=SIZE,
            browser=browser.version,
            fixture=hashlib.sha256((HTML + repr(tasks)).encode()).hexdigest(),
        )
        manifest = output / "config.json"
        if manifest.exists() and "adapter" not in json.loads(manifest.read_text()):
            config.pop(
                "adapter"
            )  # continue older runs with the original keyboard mapping
        if manifest.exists() and json.loads(manifest.read_text()) != config:
            parser.error("Run settings differ. Choose another directory.")
        manifest.write_text(json.dumps(config, indent=2))
        saved = output / "results.json"
        results = json.loads(saved.read_text()) if saved.exists() else {}
        for key, task in tasks.items():
            results.setdefault(key, {})
            for name in options.agents:
                if "success" in results[key].get(name, {}):
                    continue
                print(key, name, flush=True)
                try:
                    result = trial(
                        browser, task, name, options.steps, config.get("adapter", 1)
                    )
                except Exception as err:
                    result = dict(error=type(err).__name__)
                    print("Trial unavailable:", type(err).__name__, file=sys.stderr)
                results[key][name] = result
                print(
                    {k: v for k, v in result.items() if k not in ("trace", "outcome")},
                    flush=True,
                )
                pending = output / "results.tmp"
                pending.write_text(json.dumps(results, indent=2))
                pending.replace(output / "results.json")
            if any("error" in r for r in results[key].values()):
                sys.exit(
                    "Incomplete comparison. Stopped before spending more model calls."
                )
        (output / "report.html").write_text(render(output))


if __name__ == "__main__":
    main()
