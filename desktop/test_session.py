"""Offline session tests. All media, user input, approvals and storage are fakes."""

import asyncio
import json
import threading
from functools import wraps
from unittest.mock import AsyncMock, Mock, call

import pytest

import session


def offline(fn):
    @wraps(fn)
    def run(*args, **kwargs):
        async def bounded():
            return await asyncio.wait_for(fn(*args, **kwargs), timeout=3)

        return asyncio.run(bounded())

    return run


@pytest.fixture
def make_session(monkeypatch):
    def make(screen=True, notes=None):
        driver = Mock(cancelled=threading.Event())
        driver.stop = Mock(side_effect=driver.cancelled.set)
        driver.describe.return_value = "Left click at (2, 3)"
        driver.screenshot.return_value = b"abc"
        monkeypatch.setattr(session, "Driver", Mock(return_value=driver))
        media = Mock(connect=AsyncMock(), close=AsyncMock(), message_limit=65536)
        monkeypatch.setattr(session, "LiveMedia", Mock(return_value=media))
        return session.Session(
            screen, notes, Mock(), AsyncMock(return_value=True), Mock()
        )

    return make


def computer(ident="one", **changes):
    item = {
        "type": "computer_call",
        "call_id": ident,
        "actions": [{"type": "screenshot"}],
    }
    return {
        "type": "response.event",
        "delegation_id": "delegation",
        "event": {"type": "response.output_item.done", "item": {**item, **changes}},
    }


def function(name, text, ident="one"):
    return computer(
        ident, type="function_call", name=name, arguments=json.dumps({"text": text})
    )


async def submit(s, packet):
    s.receive(packet)
    if s.command:
        # A refusal stops the session and cancels its own task.
        await asyncio.gather(s.command, return_exceptions=True)


def sent(s):
    return [entry.args[0] for entry in s.media.send.call_args_list]


@pytest.mark.parametrize("screen", [True, False])
@pytest.mark.parametrize("memory", [True, False])
def test_config_only_grants_enabled_tools(screen, memory):
    settings = session.config(screen, memory)
    assert settings["store"] is False
    backend = settings["delegation"]["responses"]
    tools = backend.get("tools", [])
    assert [t["type"] for t in tools].count("computer") == int(screen)
    functions = [t for t in tools if t["type"] == "function"]
    names = {t["name"] for t in functions}
    assert names == {"open_browser"} | (
        {"find_location", "remember_location"} if memory else set()
    )
    for tool in functions:
        assert tool["strict"]
        if tool["name"] == "open_browser":
            assert tool["parameters"]["properties"] == {}
            assert tool["parameters"]["required"] == []
        else:
            assert tool["parameters"]["required"] == ["text"]
        assert not tool["parameters"]["additionalProperties"]
    if tools:
        assert not backend["parallel_tool_calls"]
    else:
        assert "tool_choice" not in backend


def test_note_bytes_deduplication_and_retrieval_budget():
    notes = session.Notes(["Inbox", "inbox", " bad", None, "A\nB"])
    assert notes.values == ["Inbox"]
    notes.add("é" * 80)
    for invalid in ("é" * 81, "", "a ", "ab\u202ecd", "SK-example", False):
        with pytest.raises(ValueError):
            notes.add(invalid)
    for index in range(10):
        notes.add(f"Folder {index} notes")
    assert len(notes.values) == 8
    assert notes.find("where is my") == []
    assert notes.find("FOLDER") == ["Folder 9 notes", "Folder 8 notes"]
    assert notes.find("folder notes") == ["Folder 7 notes", "Folder 6 notes"]
    assert notes.find("notes") == []


@offline
async def test_user_stop_releases_capture_before_final_usage(make_session):
    s = make_session(screen=False)
    order = []

    async def connect(key, config, screen):
        assert screen is False and config == session.config(False, False)
        s.receive({"type": "session.started"})

    def notify(kind, payload):
        order.append(kind)
        if kind == "connected":
            s.stop()

    def send(packet):
        order.append(packet["type"])
        s.receive({"type": "session.closed", "usage": {}})

    s.media.connect.side_effect = connect
    s.notify.side_effect = notify
    s.media.send.side_effect = send
    s.media.stop_capture.side_effect = lambda: order.append("capture stopped")
    await s.run("")
    assert order == ["connected", "ending", "capture stopped", "session.close", "ended"]
    assert s.closed.is_set()
    s.media.close.assert_awaited_once()


@offline
async def test_remote_close_is_idempotent(make_session):
    s = make_session()

    async def connect(*args):
        s.receive({"type": "session.started"})
        s.receive({"type": "session.closed"})
        s.receive({"type": "session.closed"})

    s.media.connect.side_effect = connect
    await s.run("")
    s.media.send.assert_not_called()
    s.media.close.assert_awaited_once()
    assert [c.args[0] for c in s.notify.call_args_list] == ["ending", "ended"]


@offline
async def test_stop_during_startup_cancels_connection(make_session):
    s = make_session()
    cancelled = asyncio.Event()

    async def connect(*args):
        s.stop()
        try:
            await asyncio.Event().wait()
        finally:
            cancelled.set()

    s.media.connect.side_effect = connect
    await s.run("")
    assert cancelled.is_set()
    s.media.close.assert_awaited_once()
    s.media.send.assert_not_called()


@offline
async def test_media_failure_does_not_expose_internal_errors(make_session):
    s = make_session()
    s.media.connect.side_effect = OSError("private diagnostic")
    await s.run("")
    assert s.stopping.is_set() and "private diagnostic" not in s.message
    s.media.close.assert_awaited_once()
    s.notify.assert_called_with("ended", s.message)


@offline
async def test_session_and_usage_deadlines(make_session, monkeypatch):
    s = make_session()
    deadlines = []

    async def expire(job, timeout):
        deadlines.append(timeout)
        task = asyncio.ensure_future(job)
        task.cancel()
        await asyncio.gather(task, return_exceptions=True)
        raise TimeoutError

    # Only replace the session's wait_for, leaving the test runner's guard intact.
    monkeypatch.setattr(
        session,
        "asyncio",
        Mock(wraps=asyncio, wait_for=expire, FIRST_COMPLETED=asyncio.FIRST_COMPLETED),
    )
    s.media.connect.side_effect = lambda *args: s.receive({"type": "session.started"})
    await s.run("")
    assert deadlines == [600, 15]
    assert "limit" in s.message and "unconfirmed" in s.message
    assert [packet["type"] for packet in sent(s)] == ["session.close"]
    s.media.close.assert_awaited_once()


@offline
async def test_mute_and_unmute_require_matching_ack(make_session):
    s = make_session()
    s.toggle()
    s.media.send.assert_not_called()
    s.receive({"type": "session.started"})
    s.toggle()
    s.toggle()
    (mute,) = sent(s)
    assert mute["type"] == "session.input_audio.mute"
    s.media.set_muted.assert_called_once_with(True)
    muted = {"type": "session.input_audio.muted", "client_event_id": mute["event_id"]}
    s.receive(dict(muted, client_event_id="unrelated"))
    s.receive(dict(muted, type="session.input_audio.unmuted"))
    assert not s.muted and s.pending
    s.receive(muted)
    assert s.muted and not s.pending
    s.toggle()
    unmute = sent(s)[1]
    assert unmute["type"] == "session.input_audio.unmute"
    assert unmute["event_id"] != mute["event_id"]
    s.receive(muted)
    assert s.muted and all(c.args[0] for c in s.media.set_muted.call_args_list)
    s.receive(
        {"type": "session.input_audio.unmuted", "client_event_id": unmute["event_id"]}
    )
    s.media.set_muted.assert_called_with(False)
    assert not s.pending and not s.muted
    assert s.notify.call_args_list == [call("mute", True), call("mute", False)]


@offline
async def test_mute_timeout_keeps_local_mic_blocked(make_session, monkeypatch):
    s = make_session()
    s.receive({"type": "session.started"})
    clock = Mock()
    monkeypatch.setattr(session, "asyncio", Mock(get_running_loop=lambda: clock))
    s.toggle()
    delay, callback, reason = clock.call_later.call_args.args
    assert delay == 5
    callback(reason)
    assert s.stopping.is_set()
    clock.call_later.return_value.cancel.assert_called_once()
    s.media.set_muted.assert_called_once_with(True)
    s.toggle()
    s.media.send.assert_called_once()


def test_captions_are_separate_bounded_and_only_for_live_session(make_session):
    s = make_session()
    packet = {"type": "session.input_transcript.delta", "delta": "hi"}
    s.receive(packet)
    s.notify.assert_not_called()
    s.receive({"type": "session.started"})
    s.receive(dict(packet, delta="q" * 500))
    s.receive(packet)
    s.receive({"type": "session.output_transcript.delta", "delta": "hello"})
    s.stop()
    s.receive(packet)
    assert s.captions == {"input": "q" * 318 + "hi", "output": "hello"}


@offline
async def test_screenshot_output_and_replay_protection(make_session):
    s = make_session()
    request = computer()
    await submit(s, request)
    assert not s.seen
    s.receive({"type": "session.started"})
    await submit(s, request)
    await submit(s, request)
    s.approve.assert_not_awaited()
    s.driver.execute.assert_not_called()
    s.driver.screenshot.assert_called_once()
    result, resume = sent(s)
    assert result["type"] == "response.item.create"
    assert result["item"]["output"]["image_url"] == "data:image/jpeg;base64,YWJj"
    assert set(result["item"]["output"]) == {"type", "image_url"}
    assert result["item"]["type"] == "computer_call_output"
    assert result["item"]["call_id"] == "one"
    assert resume["type"] == "response.create"


@offline
async def test_single_action_when_batch_is_absent(make_session):
    s = make_session()
    s.receive({"type": "session.started"})
    request = computer()
    item = request["event"]["item"]
    item["action"] = item.pop("actions")[0]
    await submit(s, request)
    s.driver.describe.assert_called_once_with([item["action"]])
    assert sent(s)[0]["item"]["type"] == "computer_call_output"


@pytest.mark.parametrize("allowed", [True, False])
@offline
async def test_desktop_approval_before_execution(make_session, allowed):
    s = make_session()
    s.receive({"type": "session.started"})
    actions = [{"type": "click", "x": 2, "y": 3, "button": "left"}]

    async def approve(title, description, image):
        assert image is s.driver.approval_image.return_value
        assert description == s.driver.describe.return_value
        s.driver.execute.assert_not_called()
        return allowed

    s.approve.side_effect = approve
    await submit(s, computer(actions=actions))
    s.approve.assert_awaited_once()
    if allowed:
        s.driver.execute.assert_called_once_with(actions)
        s.driver.screenshot.assert_called_once()
        assert not s.stopping.is_set()
    else:
        assert s.stopping.is_set()
        s.driver.execute.assert_not_called()
        s.driver.screenshot.assert_not_called()
        s.media.send.assert_not_called()


@offline
async def test_parallel_command_cancels_pending_approval(make_session):
    s = make_session()
    s.receive({"type": "session.started"})
    started = asyncio.Event()

    async def wait(*args):
        started.set()
        await asyncio.Event().wait()

    s.approve.side_effect = wait
    s.receive(computer(actions=[{"type": "move", "x": 1, "y": 2}]))
    await started.wait()
    pending = s.command
    s.receive(computer("second"))
    await asyncio.gather(pending, return_exceptions=True)
    assert pending.cancelled() and s.stopping.is_set()
    s.driver.execute.assert_not_called()
    s.media.send.assert_not_called()


@pytest.mark.parametrize(
    "reason",
    [
        "disabled",
        "frames",
        "calls",
        "safety",
        "incomplete",
        "invalid_id",
        "missing_delegation",
    ],
)
@offline
async def test_tool_limits_fail_closed(make_session, reason):
    s = make_session(screen=reason != "disabled")
    s.receive({"type": "session.started"})
    request = computer()
    item = request["event"]["item"]
    if reason == "frames":
        s.frames = 12
    elif reason == "calls":
        s.seen = {str(i) for i in range(24)}
    elif reason == "safety":
        item["pending_safety_checks"] = [{"id": "check"}]
    elif reason == "incomplete":
        item["status"] = "in_progress"
    elif reason == "invalid_id":
        item["call_id"] = "a" * 257
    elif reason == "missing_delegation":
        del request["delegation_id"]
    await submit(s, request)
    assert s.stopping.is_set()
    assert s.driver.mock_calls == [call.stop()]
    s.media.send.assert_not_called()


@pytest.mark.parametrize("allowed", [True, False])
@offline
async def test_location_save_requires_approval(make_session, allowed):
    s = make_session(screen=False, notes=session.Notes(["Files in Inbox"]))
    s.receive({"type": "session.started"})
    s.approve.return_value = allowed
    await submit(s, function("remember_location", "Notes in Projects"))
    s.approve.assert_awaited_once_with(
        "Save this location locally?", "Notes in Projects"
    )
    if allowed:
        s.save.assert_called_once_with(["Notes in Projects", "Files in Inbox"])
    else:
        s.save.assert_not_called()
    first = sent(s)[0]["item"]
    assert json.loads(first["output"]) == {"saved": allowed}
    await submit(s, function("find_location", "Inbox", "lookup"))
    assert json.loads(sent(s)[2]["item"]["output"]) == {"locations": ["Files in Inbox"]}
    s.approve.assert_awaited_once()
    assert not s.driver.mock_calls


@pytest.mark.parametrize(
    "reason", ["disabled", "unknown", "malformed", "extra", "multiline"]
)
@offline
async def test_invalid_memory_calls_cannot_read_or_save(make_session, reason):
    s = make_session(notes=None if reason == "disabled" else session.Notes(["Inbox"]))
    s.receive({"type": "session.started"})
    request = function("find_location", "Inbox")
    item = request["event"]["item"]
    if reason == "unknown":
        item["name"] = "unknown"
    elif reason == "malformed":
        item["arguments"] = "["
    elif reason == "extra":
        item["arguments"] = '{"text":"Inbox","extra":true}'
    elif reason == "multiline":
        item["arguments"] = '{"text":"a\\nb"}'
    await submit(s, request)
    assert s.stopping.is_set()
    s.approve.assert_not_awaited()
    s.save.assert_not_called()
    s.media.send.assert_not_called()


@offline
async def test_external_cancel_joins_pending_media(make_session):
    s = make_session()
    started = asyncio.Event()
    finished = asyncio.Event()

    async def connect(*args):
        started.set()
        try:
            await asyncio.Event().wait()
        finally:
            finished.set()

    s.media.connect.side_effect = connect
    running = asyncio.create_task(s.run(""))
    await started.wait()
    running.cancel()
    with pytest.raises(asyncio.CancelledError):
        await running
    assert finished.is_set()
    s.media.close.assert_awaited_once()
    s.media.send.assert_not_called()


@pytest.mark.parametrize(
    "packet",
    [
        None,
        {"type": "response.event", "event": [1]},
        {
            "type": "response.event",
            "event": {"type": "response.output_item.done", "item": [1]},
        },
        dict(computer(), delegation_id=True),
        dict(computer(), delegation_id="a" * 257),
        {"type": "response.event", "event": {"type": "response.failed"}},
        {"type": "response.event", "event": {"type": "response.cancelled"}},
        {"type": "response.event", "event": {"type": "response.incomplete"}},
        {"type": "error", "message": "private diagnostic"},
    ],
)
@offline
async def test_malformed_or_failed_request_stops_without_execution(
    make_session, packet
):
    s = make_session()
    s.receive({"type": "session.started"})
    await submit(s, packet)
    assert s.stopping.is_set() and "private diagnostic" not in s.message
    assert s.driver.mock_calls == [call.stop()]
    s.approve.assert_not_awaited()
    s.media.send.assert_not_called()


@offline
async def test_end_while_approval_open_cancels_execution(make_session):
    s = make_session()
    s.receive({"type": "session.started"})
    waiting = asyncio.Event()

    async def approve(*args):
        waiting.set()
        await asyncio.Event().wait()

    s.approve.side_effect = approve
    s.receive(computer(actions=[{"type": "keypress", "keys": ["enter"]}]))
    await waiting.wait()
    task = s.command
    s.stop()
    await asyncio.gather(task, return_exceptions=True)
    assert task.cancelled()
    s.driver.execute.assert_not_called()
    s.driver.screenshot.assert_not_called()
    s.media.send.assert_not_called()


@pytest.mark.parametrize("limit", [8192, 65536, 65537, 220 * 1024])
@offline
async def test_screenshot_budget_includes_escaped_metadata_and_padding(
    make_session, limit
):
    s = make_session()
    s.receive({"type": "session.started"})
    s.media.message_limit = limit
    s.driver.screenshot.side_effect = lambda budget: bytes(budget - 2)
    await submit(s, computer('🚀"' * 128))
    packet, resume = sent(s)
    size = len(session.encode_event(packet).encode("utf-8"))
    assert limit - 3 <= size <= limit
    assert packet["item"]["output"]["image_url"].endswith("==")
    assert resume["type"] == "response.create"


@offline
async def test_tiny_channel_blocks_before_execution(make_session):
    s = make_session()
    s.receive({"type": "session.started"})
    s.media.message_limit = 512
    await submit(s, computer(actions=[{"type": "keypress", "keys": ["enter"]}]))
    assert s.stopping.is_set()
    s.approve.assert_not_awaited()
    s.driver.execute.assert_not_called()
    s.driver.screenshot.assert_not_called()
    s.media.send.assert_not_called()


@offline
async def test_end_interrupts_running_worker_and_blocks_next_tool(make_session):
    s = make_session()
    loop = asyncio.get_running_loop()
    started = asyncio.Event()
    finished = asyncio.Event()

    def execute(_actions):
        loop.call_soon_threadsafe(started.set)
        if s.driver.cancelled.wait(timeout=1):
            loop.call_soon_threadsafe(finished.set)

    s.driver.execute.side_effect = execute
    s.receive({"type": "session.started"})
    s.receive(computer(actions=[{"type": "type", "text": "abc"}]))
    command = s.command
    await started.wait()
    s.receive({"type": "session.output_transcript.delta", "delta": "still running"})
    assert s.captions["output"] == "still running"
    s.receive({"type": "session.closed"})
    s.receive(computer("next"))
    await finished.wait()
    await asyncio.gather(command, return_exceptions=True)
    assert s.driver.cancelled.is_set() and s.stopping.is_set()
    s.driver.execute.assert_called_once()
    s.driver.screenshot.assert_not_called()
    s.media.send.assert_not_called()


@offline
async def test_stop_after_tool_output_prevents_continuation(make_session):
    s = make_session()
    s.receive({"type": "session.started"})
    s.media.send.side_effect = lambda packet: s.stop()
    await submit(s, computer())
    assert [p["type"] for p in sent(s)] == ["response.item.create"]


@offline
async def test_wait_only_captures_fresh_frame(make_session):
    s = make_session()
    s.receive({"type": "session.started"})
    await submit(s, computer(actions=[{"type": "wait"}]))
    s.driver.screenshot.assert_called_once()
    s.driver.execute.assert_not_called()
    s.approve.assert_not_awaited()
    assert "detail" not in sent(s)[0]["item"]["output"]


@pytest.mark.parametrize(
    "permitted,available", [(True, True), (False, True), (True, False)]
)
@offline
async def test_browser_requires_approval_and_single_dispatch(
    make_session, monkeypatch, permitted, available
):
    s = make_session(screen=False)
    s.receive({"type": "session.started"})
    launcher = Mock(return_value=available)
    monkeypatch.setattr(session, "open_browser", launcher)
    s.approve.return_value = permitted
    packet = computer(type="function_call", name="open_browser", arguments="{}")
    await submit(s, packet)
    await submit(s, packet)
    s.approve.assert_awaited_once()
    assert "about:blank" in s.approve.await_args.args[1]
    if permitted:
        launcher.assert_called_once_with(s.driver.cancelled)
    else:
        launcher.assert_not_called()
    if permitted and available:
        assert json.loads(sent(s)[0]["item"]["output"]) == {"launch_requested": True}
    else:
        assert s.stopping.is_set() and not sent(s)
    s.driver.screenshot.assert_not_called()


@pytest.mark.parametrize(
    "args", ['{"url":"about:blank"}', '{"keys":[]}', "null", "[]", "bad"]
)
@offline
async def test_browser_rejects_all_arguments(make_session, monkeypatch, args):
    s = make_session()
    launcher = Mock()
    monkeypatch.setattr(session, "open_browser", launcher)
    s.receive({"type": "session.started"})
    await submit(s, computer(type="function_call", name="open_browser", arguments=args))
    s.approve.assert_not_awaited()
    launcher.assert_not_called()
    assert s.stopping.is_set()


def test_windows_browser_fixed_blank_only(monkeypatch):
    import browser

    api = Mock()
    api.ShellExecuteW.return_value = 42
    monkeypatch.setattr(browser.sys, "platform", "win32")
    monkeypatch.setattr(browser.c, "WinDLL", Mock(return_value=api), raising=False)
    monkeypatch.setattr(browser, "_windows_browser", lambda: r"C:\Browser\firefox.exe")
    cancelled = threading.Event()
    assert browser.open_browser(cancelled)
    cancelled.set()
    assert not browser.open_browser(cancelled)
    api.ShellExecuteW.assert_called_once_with(
        None, "open", r"C:\Browser\firefox.exe", "about:blank", None, 1
    )


def test_linux_browser_never_uses_environment_shell(monkeypatch):
    from PySide6 import QtCore

    import browser

    gio = Mock()
    gio.g_app_info_get_executable.return_value = b"/bin/sh"
    monkeypatch.setattr(browser.sys, "platform", "linux")
    monkeypatch.setattr(browser.c, "CDLL", Mock(return_value=gio))
    process = Mock()
    process.return_value.startDetached.return_value = (True, 1)
    monkeypatch.setattr(QtCore, "QProcess", process)
    assert not browser.open_browser(threading.Event())
    process.assert_not_called()
    monkeypatch.setattr(browser, "_linux_browser", lambda: "/usr/bin/firefox")
    assert browser.open_browser(threading.Event())
    process.return_value.setArguments.assert_called_once_with(["about:blank"])
    process.return_value.setProgram.assert_called_once_with("/usr/bin/firefox")
