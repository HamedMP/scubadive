"""Offline desktop tests. Neither capture nor input uses real OS resources."""

import io
import os
import random
import sys
from types import SimpleNamespace
from unittest.mock import Mock, call

import pytest
from PIL import Image

import driver

CLICK = {"type": "click", "x": 720, "y": 360, "button": "left"}


@pytest.fixture
def desktop(monkeypatch):
    context = SimpleNamespace(
        focus=(200, os.getpid() + 1),
        primary_monitor={"left": -2880, "top": 10, "width": 2880, "height": 1440},
        now=50,
        post=Mock(),
    )

    class Capture:
        def __enter__(self):
            self.primary_monitor = context.primary_monitor.copy()
            return self

        def __exit__(self, *exc):
            pass

        def grab(self, monitor):
            assert monitor == context.primary_monitor
            size = monitor["width"], monitor["height"]
            return SimpleNamespace(size=size, rgb=bytes(size[0] * size[1] * 3))

    monkeypatch.setattr(driver.mss, "MSS", Capture)
    monkeypatch.setattr(
        driver, "time", SimpleNamespace(monotonic=lambda: context.now, sleep=Mock())
    )
    d = context.driver = driver.Driver()
    monkeypatch.setattr(d, "_focus", lambda: context.focus)
    monkeypatch.setattr(d, "_target_pid", lambda point: context.focus[1])
    monkeypatch.setattr(d, "_post", context.post)
    return context


def test_frame_binding_and_scaling(desktop):
    d = desktop.driver
    with pytest.raises(RuntimeError):
        d.describe([CLICK])
    jpeg = d.screenshot()
    assert Image.open(io.BytesIO(jpeg)).size == (1440, 720)
    assert d.describe([CLICK]) == "1. Left click at (720, 360)"
    d.execute([CLICK])
    assert desktop.post.call_args.args[0].point == (-1440, 730)
    with pytest.raises(RuntimeError):
        d.execute([CLICK])
    desktop.post.assert_called_once()


def test_high_entropy_jpeg_fits_channel():
    size = (1440, 1080)
    data = random.Random(12).randbytes(3 * size[0] * size[1])
    jpeg, actual = driver._encode(Image.frombytes("RGB", size, data))
    assert len(jpeg) <= 130 * 1024
    image = Image.open(io.BytesIO(jpeg))
    assert image.format == "JPEG" and image.size == actual


@pytest.mark.parametrize(
    "change", ["expired", "display", "window", "process", "actions", "new_frame"]
)
def test_stale_or_altered_approval(desktop, change):
    d = desktop.driver
    d.screenshot()
    actions = [CLICK]
    d.describe(actions)
    if change == "expired":
        desktop.now += 20
    elif change == "display":
        desktop.primary_monitor["left"] += 1
    elif change == "window":
        desktop.focus = (201, desktop.focus[1])
    elif change == "process":
        desktop.focus = (200, 0)
    elif change == "actions":
        actions = [dict(CLICK, button="right")]
    else:
        d.screenshot()
    with pytest.raises(RuntimeError):
        d.execute(actions)
    desktop.post.assert_not_called()


def test_no_input_to_own_app_or_missing_focus(desktop):
    for focus in ((0, 0), (3, os.getpid())):
        desktop.focus = focus
        desktop.driver.screenshot()
        with pytest.raises(RuntimeError):
            desktop.driver.describe([CLICK])


def test_batch_stops_on_focus_change(desktop):
    def switch(*args):
        desktop.focus = (30, 60)

    desktop.post.side_effect = switch
    actions = [CLICK, {"type": "type", "text": "test"}]
    desktop.driver.screenshot()
    desktop.driver.describe(actions)
    with pytest.raises(RuntimeError):
        desktop.driver.execute(actions)
    desktop.post.assert_called_once()


def test_reject_invalid_actions_before_posting(desktop):
    d = desktop.driver
    d.screenshot()
    for invalid in (
        None,
        [],
        [CLICK] * 9,
        [CLICK, {}],
        [dict(CLICK, x=False)],
        [dict(CLICK, y=720)],
        [dict(CLICK, button="extra")],
        [dict(CLICK, x=3.0)],
        [dict(CLICK, x=-1)],
        [dict(CLICK, button="left", unknown=True)],
        [{"type": "shell"}],
        [{"type": "type", "text": "a\nb"}],
        [{"type": "type", "text": "a\u202eb"}],
        [{"type": "type", "text": "a" * 300}] * 2,
        [{"type": "keypress", "keys": ["ctrl", "control", "a"]}],
        [{"type": "scroll", "x": 10, "y": 10, "scroll_x": 4000, "scroll_y": 0}],
    ):
        with pytest.raises(ValueError):
            d.describe(invalid)
    desktop.post.assert_not_called()


def test_commands_use_fake_controllers_only(desktop, monkeypatch):
    keys, pointer = Mock(), Mock()
    monkeypatch.setitem(
        sys.modules,
        "pynput",
        SimpleNamespace(
            keyboard=SimpleNamespace(Controller=lambda: keys, Key={"ctrl": "Control"}),
            mouse=SimpleNamespace(Controller=lambda: pointer, Button={"left": "Left"}),
        ),
    )
    d = desktop.driver
    monkeypatch.setattr(d, "_post", driver.Driver._post.__get__(d))
    actions = [
        {"type": "move", "x": 1, "y": 2},
        {"type": "double_click", "x": 20, "y": 30},
        {"type": "scroll", "x": 12, "y": 15, "scroll_x": 0, "scroll_y": 250},
        {"type": "keypress", "keys": ["CTRL", "a"]},
        {"type": "type", "text": 'a"b'},
        {"type": "screenshot"},
    ]
    d.screenshot()
    description = d.describe(actions)
    assert "Press Ctrl + a" in description and 'Type "a\\"b"' in description
    d.execute(actions)
    assert pointer.position == (-2856, 40)
    pointer.scroll.assert_called_once_with(0, -3)
    pointer.click.assert_called_once_with("Left", 2)
    assert keys.method_calls == [
        call.press("Control"),
        call.tap("a"),
        call.release("Control"),
        call.type("a"),
        call.type('"'),
        call.type("b"),
    ]
    keys.tap.side_effect = OSError("simulated failure")
    d.screenshot()
    d.describe(actions)
    with pytest.raises(OSError):
        d.execute(actions)
    assert keys.method_calls[-1] == call.release("Control")


def test_wayland_refused(monkeypatch):
    monkeypatch.setattr(driver.sys, "platform", "linux")
    monkeypatch.setenv("WAYLAND_DISPLAY", "wayland-0")
    with pytest.raises(RuntimeError, match="X11"):
        driver.Driver().screenshot()


def test_small_budget_updates_coordinate_mapping(desktop):
    d = desktop.driver
    jpeg = d.screenshot(4096)
    width, height = Image.open(io.BytesIO(jpeg)).size
    assert width < 1440 and len(jpeg) <= 4096
    actions = [dict(CLICK, x=width - 1, y=height - 1)]
    d.describe(actions)
    d.execute(actions)
    assert desktop.post.call_args.args[0].point == (
        -2880 + (width - 1) * 2880 // width,
        10 + (height - 1) * 1440 // height,
    )
    with pytest.raises(ValueError):
        d.screenshot(256)


def test_cancel_between_characters_blocks_remaining_input(desktop, monkeypatch):
    d = desktop.driver
    keys, pointer = Mock(), Mock()
    monkeypatch.setitem(
        sys.modules,
        "pynput",
        SimpleNamespace(
            keyboard=SimpleNamespace(Controller=lambda: keys),
            mouse=SimpleNamespace(Controller=lambda: pointer),
        ),
    )
    monkeypatch.setattr(d, "_post", driver.Driver._post.__get__(d))
    actions = [{"type": "type", "text": "example"}, CLICK]
    keys.type.side_effect = lambda char: d.cancelled.set()
    d.screenshot()
    d.describe(actions)
    with pytest.raises(RuntimeError, match="ended"):
        d.execute(actions)
    keys.type.assert_called_once_with("e")
    pointer.click.assert_not_called()
    with pytest.raises(RuntimeError, match="ended"):
        d.screenshot()


def test_approval_uses_exact_jpeg_and_screenshot_coordinates(desktop):
    d = desktop.driver
    jpeg = d.screenshot()
    commands = [
        {"type": "move", "x": 40, "y": 50},
        {"type": "keypress", "keys": ["esc"]},
        CLICK,
        {"type": "scroll", "x": 0, "y": 30, "scroll_x": 0, "scroll_y": 200},
    ]
    text = d.describe(commands)
    assert text.splitlines()[2] == "3. Left click at (720, 360)"
    image = d.approval_image()
    assert image.jpeg == jpeg
    assert image.expires == desktop.now + 20
    assert image.markers == ((1, 40, 50), (3, 720, 360), (4, 0, 30))
    d.stop()
    assert d._frame is None
    with pytest.raises(RuntimeError):
        d.approval_image()


@pytest.mark.parametrize("pid", [0, os.getpid()])
def test_pointer_cannot_target_own_or_unknown_window(desktop, monkeypatch, pid):
    d = desktop.driver
    d.screenshot()
    d.describe([CLICK])
    monkeypatch.setattr(d, "_target_pid", lambda point: pid)
    with pytest.raises(RuntimeError, match="outside Scubadive"):
        d.execute([CLICK])
    desktop.post.assert_not_called()
    d.screenshot()
    with pytest.raises(RuntimeError, match="outside Scubadive"):
        d.describe([CLICK])


def test_x11_owner_inside_window_manager_frame(monkeypatch):
    monkeypatch.setitem(
        sys.modules, "Xlib", SimpleNamespace(Xatom=SimpleNamespace(CARDINAL=6))
    )
    display = Mock()
    root = display.screen.return_value.root
    manager, child = Mock(), Mock()
    root.translate_coords.return_value.child = manager
    manager.get_full_property.return_value = None
    manager.translate_coords.return_value.child = child
    child.get_full_property.return_value.value = [os.getpid()]
    assert driver._x11_target(display, (4, 9)) == os.getpid()
    manager.translate_coords.assert_called_once_with(root, 4, 9)


def test_win32_target_looks_up_pid_by_physical_point(monkeypatch):
    import ctypes

    user = Mock()
    user.WindowFromPoint.return_value = 456

    def owner(hwnd, out):
        assert hwnd.value == 456
        out._obj.value = os.getpid()
        return 1

    user.GetWindowThreadProcessId.side_effect = owner
    monkeypatch.setattr(ctypes, "WinDLL", lambda *args, **kwargs: user, raising=False)
    assert driver._windows_target((-123, 456)) == os.getpid()
    point = user.WindowFromPoint.call_args.args[0]
    assert (point.x, point.y) == (-123, 456)


def test_hover_exposing_scubadive_blocks_click(desktop, monkeypatch):
    pointer = Mock()
    monkeypatch.setitem(
        sys.modules,
        "pynput",
        SimpleNamespace(
            keyboard=SimpleNamespace(Controller=Mock),
            mouse=SimpleNamespace(Controller=lambda: pointer, Button={"left": "Left"}),
        ),
    )
    d = desktop.driver
    monkeypatch.setattr(d, "_post", driver.Driver._post.__get__(d))
    monkeypatch.setattr(
        d,
        "_target_pid",
        lambda point: os.getpid() if pointer.position == point else desktop.focus[1],
    )
    d.screenshot()
    d.describe([CLICK])
    with pytest.raises(RuntimeError, match="outside Scubadive"):
        d.execute([CLICK])
    pointer.click.assert_not_called()
