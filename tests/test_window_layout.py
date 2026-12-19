"""Native window results reach Live and the planner; no model or OS calls."""

import asyncio
import json
from pathlib import Path

import pytest

from freefall.brain.prompt import system_prompt
from freefall.act.executor import ExecResult
from freefall.commands import GUIDE_VERBS, MUTATING, WINDOW_LAYOUTS, Command, Rejected, parse_line
from freefall.live.agent import act_failed
from freefall.server.dispatch import WireSink
from test_live_agent_refs import _session as live_session


def _session():
    s = live_session()
    s.local = False  # fake remote Mac executor, not Python's local executor
    s.modes.add("guide")
    return s


def test_layout_grammar_matches_protocol_and_rejects_ambiguous_targets():
    root = Path(__file__).resolve().parents[1]
    spec = json.loads((root / "protocol/freefall-protocol.v1.json").read_text())
    assert WINDOW_LAYOUTS == set(spec["x-window-layout"]["layouts"])
    for layout in WINDOW_LAYOUTS:
        command = parse_line(f"tile w12 {layout}")
        assert isinstance(command, Command)
        assert command.args == {"window": "w12", "layout": layout}
    for line in [
        'windows ""',
        "tile Chrome left-half",
        "tile w0 left-half",
        "tile w1 arbitrary",
        "tile w1 left-half extra",
    ]:
        assert isinstance(parse_line(line), Rejected)
    assert "windows" in GUIDE_VERBS and "windows" not in MUTATING
    assert "tile" in MUTATING and "tile" not in GUIDE_VERBS


@pytest.mark.parametrize("supported,guide", [(False, False), (True, False), (True, True)])
def test_only_supporting_acting_clients_get_layout_instructions(supported, guide):
    async def run():
        s = _session()
        if supported:
            s.capabilities.add("window-layout")
        if guide:
            s.mode = "guide"
        await s.live_start()
        try:
            assert ("tile w1 left-third" in s.live.backend.system) == (supported and not guide)
        finally:
            await s.live_stop()

    asyncio.run(run())
    prompt = system_prompt(platform="macos", app_client=True, window_layout=supported, guide=guide)
    assert ("tile w1 left-third" in prompt) == (supported and not guide)


def test_live_window_inventory_and_followup_reach_client_and_return_results():
    async def run():
        s = _session()
        s.capabilities.add("window-layout")
        sent = []
        title = 'work (ok) "quoted"\nnot a command'

        async def request(key, kind, timeout, **data):
            assert kind == "computer.commands"
            line = data["cmds"][0]["line"]
            sent.append(line)
            if line.startswith("windows"):
                ref = "w3" if "Terminal" in line else "w1"
                result = {"windows": [{"ref": ref, "title": title, "frame": [0, 25, 500, 900]}]}
            else:
                result = {"ref": line.split()[1], "actual": [0, 25, 500, 900]}
            return {"ok": True, "observed": {"window_result": json.dumps(result)}}

        s.request = request
        await s.live_start()
        try:
            # Each act uses the real SessionBrain / WireSink path. No planner
            # call or coordinate resolver is needed for native window commands.
            inventory = await s.live.tool_act(['windows "Chrome"'])
            assert inventory["ok"] and "w1" in inventory["done"][0]
            assert "window_result=" in inventory["done"][0]
            assert not act_failed(inventory["done"][0])
            assert "\n" not in inventory["done"][0]  # titles cannot introduce command lines
            assert (await s.live.tool_act(["tile w1 left-third"]))["ok"]
            assert (await s.live.tool_act(['windows "Terminal"']))["ok"]
            assert (await s.live.tool_act(["tile w3 right-third"]))["ok"]
            assert sent == ['windows "Chrome"', "tile w1 left-third", 'windows "Terminal"', "tile w3 right-third"]
        finally:
            await s.live_stop()

    asyncio.run(run())


def test_planner_receives_window_inventory_before_choosing_a_reference(monkeypatch):
    from brain_host import as_brain_host
    from test_brain import make

    as_brain_host(monkeypatch, "macos")
    brain, provider, _, _ = make(
        ['windows "Chrome"\n', 'tile w7 left-half\ndone "placed"\n'],
        window_layout=True,
        app_client=True,
        platform="macos",
        verify_done=False,
    )
    sent = []

    async def execute(cmd, frame):
        sent.append(cmd.raw)
        data = '{"windows":[{"ref":"w7","title":"Work"}]}' if cmd.verb == "windows" else '{"ref":"w7"}'
        return ExecResult(cmd, window_result=data if cmd.verb in {"windows", "tile"} else None)

    brain.executor.execute = execute
    asyncio.run(brain.run("Put the Work window on the left"))
    context = str(provider.calls[1]["messages"][-1].content)
    assert "window_result=" in context and "w7" in context and "Work" in context
    assert sent[:2] == ['windows "Chrome"', "tile w7 left-half"]


@pytest.mark.parametrize(
    "mode,supported,line,error",
    [
        ("dry-run", False, 'windows "Chrome"', "window_layout_unsupported"),
        ("dry-run", False, "tile w1 left-half", "window_layout_unsupported"),
        ("guide", True, "tile w1 left-half", "guide_mode"),
    ],
)
def test_unsupported_and_guide_actions_never_reach_client(mode, supported, line, error):
    async def run():
        s = _session()
        s.mode = mode
        if supported:
            s.capabilities.add("window-layout")

        async def request(*args, **kwargs):
            pytest.fail("refused command reached client")

        s.request = request
        result = await WireSink(s).execute(parse_line(line), s.ring.newest())
        assert result.error.startswith(error)

    asyncio.run(run())


@pytest.mark.parametrize(
    "reply,error",
    [
        ({"ok": True}, "window_result_missing"),
        ({"ok": False, "error": "window_layout_failed: constrained"}, "window_layout_failed"),
    ],
)
def test_failed_or_missing_native_verification_stops_live_batch(reply, error):
    async def run():
        s = _session()
        s.capabilities.add("window-layout")
        sent = []

        async def request(key, kind, timeout, **data):
            sent.extend(c["line"] for c in data["cmds"])
            return reply

        s.request = request
        await s.live_start()
        try:
            result = await s.live.tool_act(["tile w1 left-half", "tile w2 right-half"])
            assert not result["ok"] and error in str(result)
            assert sent == ["tile w1 left-half"]
        finally:
            await s.live_stop()

    asyncio.run(run())
