"""One screenshot and one locally approved input batch at a time.

Call serially on the desktop worker. The UI must show describe() as plain text
and obtain explicit approval before calling execute() with the same actions.
"""

from __future__ import annotations

import io
import json
import os
import sys
import threading
import time
from contextlib import ExitStack
from dataclasses import dataclass

import mss
from PIL import Image

MIN_JPEG_BYTES = 640
_MAX_JPEG = 130 * 1024
_MAX_AGE = 20
_INVALID = "Unsupported or invalid desktop action."
_STALE = "Desktop or focus changed. Request a new screenshot."
_MODIFIERS = {"ctrl", "alt", "shift", "cmd"}
_ALIASES = {
    "control": "ctrl",
    "meta": "cmd",
    "command": "cmd",
    "super": "cmd",
    "win": "cmd",
    "option": "alt",
    "return": "enter",
    "escape": "esc",
    " ": "space",
    "pageup": "page_up",
    "pagedown": "page_down",
    "arrowup": "up",
    "arrowdown": "down",
    "arrowleft": "left",
    "arrowright": "right",
}
_KEYS = {
    "enter",
    "esc",
    "space",
    "backspace",
    "delete",
    "home",
    "end",
    "tab",
    "page_up",
    "page_down",
    "left",
    "right",
    "up",
    "down",
    *(f"f{n}" for n in range(1, 13)),
}
_FIELDS = {
    "screenshot": set(),
    "type": {"text"},
    "keypress": {"keys"},
    "click": {"x", "y", "button", "keys"},
    "double_click": {"x", "y", "keys"},
    "move": {"x", "y", "keys"},
    "scroll": {"x", "y", "scroll_x", "scroll_y", "keys"},
}


def _windows_focus() -> tuple[int, int]:
    import ctypes as c
    from ctypes import wintypes as w

    user = c.WinDLL("user32", use_last_error=True)
    user.OpenInputDesktop.restype = w.HANDLE
    user.GetForegroundWindow.restype = w.HWND
    # Deny input on secure desktops, during lock, or without a foreground app.
    desk = user.OpenInputDesktop(0, False, 1)  # DESKTOP_READOBJECTS
    if not desk:
        raise RuntimeError("Unlock the interactive Windows desktop.")
    try:
        name = c.create_unicode_buffer(256)
        needed = w.DWORD()
        if (
            not user.GetUserObjectInformationW(
                w.HANDLE(desk), 2, name, c.sizeof(name), c.byref(needed)
            )
            or name.value.lower() != "default"
        ):
            raise RuntimeError("Switch back to the normal Windows desktop.")
    finally:
        user.CloseDesktop(w.HANDLE(desk))
    hwnd = user.GetForegroundWindow()
    pid = w.DWORD()
    if not hwnd or not user.GetWindowThreadProcessId(w.HWND(hwnd), c.byref(pid)):
        raise RuntimeError("Focus a desktop window first.")
    return hwnd, pid.value


def _windows_target(point):
    import ctypes as c
    from ctypes import wintypes as w

    user = c.WinDLL("user32", use_last_error=True)
    user.WindowFromPoint.argtypes = [w.POINT]
    user.WindowFromPoint.restype = w.HWND
    hwnd = user.WindowFromPoint(w.POINT(*point))
    pid = w.DWORD()
    if not hwnd or not user.GetWindowThreadProcessId(w.HWND(hwnd), c.byref(pid)):
        return 0
    return pid.value


def _x11_target(display, point):
    from Xlib import Xatom

    # A window manager may wrap the client inside a frame. Descend at the
    # actual screen point and retain the innermost known client owner.
    root = window = display.screen().root
    pid_atom = display.intern_atom("_NET_WM_PID")
    pid = 0
    for _ in range(32):
        window = window.translate_coords(root, *point).child
        if not window:
            return pid
        prop = window.get_full_property(pid_atom, Xatom.CARDINAL)
        if prop is not None and len(prop.value):
            pid = int(prop.value[0])
            if pid == os.getpid():
                return pid
    return 0


def _x11_focus(display) -> tuple[int, int]:
    from Xlib import X, Xatom

    root = display.screen().root
    if root.screensaver_query_info().state in (1, 2):
        raise RuntimeError("Unlock your X11 desktop first.")
    window = display.get_input_focus().focus
    if window in (X.NONE, X.PointerRoot):
        return 0, 0
    focus = window.id
    pid_atom = display.intern_atom("_NET_WM_PID")
    # Toolkits often focus a child of the top-level application window.
    for _ in range(32):
        if window.id == root.id:
            break
        prop = window.get_full_property(pid_atom, Xatom.CARDINAL)
        if prop is not None and len(prop.value):
            return focus, int(prop.value[0])
        window = window.query_tree().parent
    return focus, 0


def _encode(
    image: Image.Image, budget: int = _MAX_JPEG
) -> tuple[bytes, tuple[int, int]]:
    budget = min(_MAX_JPEG, budget)
    if budget < MIN_JPEG_BYTES:
        raise ValueError("Data channel too small for a JPEG screenshot.")
    image.thumbnail((1440, 1440), Image.Resampling.LANCZOS)
    while True:
        for quality in (80, 60, 42):
            data = io.BytesIO()
            image.save(data, format="JPEG", quality=quality)
            if data.tell() <= budget:
                return data.getvalue(), image.size
        if image.size == (1, 1):
            raise ValueError("Screenshot exceeds the data channel limit.")
        image.thumbnail(tuple(max(1, n * 3 // 4) for n in image.size))


@dataclass(frozen=True)
class ApprovalImage:
    jpeg: bytes
    markers: tuple[tuple[int, int, int], ...]
    expires: float


@dataclass(frozen=True)
class _Frame:
    monitor: dict
    focus: tuple[int, int]
    size: tuple[int, int]
    taken: float
    jpeg: bytes

    def position(self, x, y):
        width, height = self.size
        if (
            type(x) is not int
            or type(y) is not int
            or not (0 <= x < width and 0 <= y < height)
        ):
            raise ValueError(_INVALID)
        m = self.monitor
        return m["left"] + x * m["width"] // width, m["top"] + y * m["height"] // height


@dataclass(frozen=True)
class _Command:
    kind: str
    label: str
    modifiers: tuple = ()
    value: str = ""
    point: tuple | None = None
    wheels: tuple = (0, 0)
    pixel: tuple | None = None


def _chord(keys, needs_key):
    if keys is None:
        keys = []
    if not isinstance(keys, list) or len(keys) > 5:
        raise ValueError(_INVALID)
    mods = []
    key = ""
    for name in keys:
        if not isinstance(name, str) or not name.isascii() or len(name) > 16:
            raise ValueError(_INVALID)
        name = _ALIASES.get(name.lower(), name.lower())
        if name in _MODIFIERS and name not in mods:
            mods.append(name)
        elif (
            needs_key
            and not key
            and (name in _KEYS or (len(name) == 1 and name.isprintable()))
        ):
            key = name
        else:
            raise ValueError(_INVALID)
    if needs_key and not key:
        raise ValueError(_INVALID)
    return tuple(mods), key


def _ticks(delta):
    if type(delta) is not int or abs(delta) > 3000:
        raise ValueError(_INVALID)
    return (1 if delta >= 0 else -1) * ((abs(delta) + 99) // 100)


def _parse(actions, frame):
    if not isinstance(actions, list) or not 1 <= len(actions) <= 8:
        raise ValueError(_INVALID)
    text_budget = 512
    commands = []
    for action in actions:
        kind = action.get("type") if isinstance(action, dict) else None
        if (
            not isinstance(kind, str)
            or kind not in _FIELDS
            or action.keys() - _FIELDS[kind] - {"type"}
        ):
            raise ValueError(_INVALID)
        if kind == "screenshot":
            commands.append(_Command(kind, "Capture primary screen"))
            continue
        if not frame:
            raise RuntimeError("Request a screenshot before sending input.")
        mods, key = _chord(action.get("keys"), kind == "keypress")
        prefix = "".join(
            ("Windows/Super" if m == "cmd" else m.title()) + " + " for m in mods
        )
        if kind == "keypress":
            commands.append(_Command(kind, "Press " + prefix + key, mods, key))
        elif kind == "type":
            text = action.get("text")
            if (
                not isinstance(text, str)
                or not 0 < len(text) <= text_budget
                or not text.isprintable()
            ):
                raise ValueError(_INVALID)
            text_budget -= len(text.encode())
            if text_budget < 0:
                raise ValueError(_INVALID)
            commands.append(
                _Command(
                    kind, "Type " + json.dumps(text, ensure_ascii=False), value=text
                )
            )
        else:
            x, y = action.get("x"), action.get("y")
            point = frame.position(x, y)
            button = "left"
            wheels = (0, 0)
            if kind == "click":
                button = action.get("button")
                if button not in ("left", "right", "middle"):
                    raise ValueError(_INVALID)
                label = button.title() + " click"
            elif kind == "scroll":
                wheels = _ticks(action.get("scroll_x")), -_ticks(action.get("scroll_y"))
                label = f"Scroll {wheels[0]} right, {wheels[1]} up (wheel steps)"
            else:
                label = "Move pointer" if kind == "move" else "Double click"
            commands.append(
                _Command(
                    kind,
                    f"{prefix}{label} at ({x}, {y})",
                    mods,
                    button,
                    point,
                    wheels,
                    (x, y),
                )
            )
    return tuple(commands)


class Driver:
    def __init__(self):
        self.cancelled = threading.Event()
        self._frame = None
        self._preview = None
        self._display = None
        self._controls = None

    def _focus(self):
        if sys.platform == "win32":
            return _windows_focus()
        if (
            sys.platform != "linux"
            or not os.getenv("DISPLAY")
            or os.getenv("WAYLAND_DISPLAY")
            or os.getenv("XDG_SESSION_TYPE", "").lower() == "wayland"
        ):
            raise RuntimeError("Desktop input requires Windows or an X11 session.")
        if self._display is None:
            from Xlib.display import Display

            self._display = Display()
        return _x11_focus(self._display)

    def _target_pid(self, point):
        if sys.platform == "win32":
            return _windows_target(point)
        return _x11_target(self._display, point)

    def _check_target(self, command):
        if command.point is not None:
            pid = self._target_pid(command.point)
            if not pid or pid == os.getpid():
                raise RuntimeError("Choose a target window outside Scubadive.")

    def stop(self):
        self.cancelled.set()
        self._frame = self._preview = None

    def _check_cancelled(self):
        if self.cancelled.is_set():
            raise RuntimeError("Desktop session ended.")

    def screenshot(self, budget: int = _MAX_JPEG) -> bytes:
        self._check_cancelled()
        self._frame = self._preview = None
        focus = self._focus()
        taken = time.monotonic()
        with mss.MSS() as capture:
            monitor = capture.primary_monitor
            self._check_cancelled()
            shot = capture.grab(monitor)
            image = Image.frombytes("RGB", shot.size, shot.rgb)
        data, size = _encode(image, budget)
        self._check_cancelled()
        if focus != self._focus():
            raise RuntimeError(_STALE)
        self._frame = _Frame(monitor, focus, size, taken, data)
        # Stop may race the final focus check on the capture worker.
        if self.cancelled.is_set():
            self._frame = None
            self._check_cancelled()
        return data

    def _check(self, frame, check_monitor=True):
        self._check_cancelled()
        window, pid = frame.focus
        if not window or pid == os.getpid():
            raise RuntimeError("Focus a window outside Scubadive first.")
        if time.monotonic() - frame.taken >= _MAX_AGE or self._focus() != frame.focus:
            raise RuntimeError(_STALE)
        if check_monitor:
            # MSS caches monitor enumeration for the lifetime of the instance.
            with mss.MSS() as capture:
                if frame.monitor != capture.primary_monitor:
                    raise RuntimeError(_STALE)
        self._check_cancelled()

    def describe(self, actions: list[dict]) -> str:
        self._preview = None
        commands = _parse(actions, self._frame)
        if any(c.kind != "screenshot" for c in commands):
            self._check(self._frame)
            for command in commands:
                self._check_target(command)
        self._preview = commands
        if any(c.pixel is not None for c in commands):
            return "\n".join(f"{n}. {c.label}" for n, c in enumerate(commands, 1))
        return "\n".join(c.label for c in commands)

    def approval_image(self) -> ApprovalImage:
        if not self._frame or not self._preview:
            raise RuntimeError(_STALE)
        markers = tuple(
            (number, *command.pixel)
            for number, command in enumerate(self._preview, 1)
            if command.pixel is not None
        )
        return ApprovalImage(self._frame.jpeg, markers, self._frame.taken + _MAX_AGE)

    def execute(self, actions: list[dict]) -> None:
        self._check_cancelled()
        frame, preview = self._frame, self._preview
        self._frame = self._preview = None
        commands = _parse(actions, frame)
        if commands != preview:
            raise RuntimeError("Desktop actions differ from the approval preview.")
        for command in commands:
            if command.kind == "screenshot":
                continue  # The caller captures the resulting screen.
            self._check(frame)
            self._check_target(command)
            self._post(command, frame)
            time.sleep(0.08)

    def _post(self, command, frame):
        from pynput import keyboard, mouse

        if self._controls is None:
            self._controls = keyboard.Controller(), mouse.Controller()
        keys, pointer = self._controls
        self._check(frame, check_monitor=False)
        with ExitStack() as held:
            for name in command.modifiers:
                self._check_cancelled()
                modifier = keyboard.Key[name]
                keys.press(modifier)
                held.callback(keys.release, modifier)
            self._check_cancelled()
            if command.kind == "keypress":
                value = command.value
                keys.tap(value if len(value) == 1 else keyboard.Key[value])
            elif command.kind == "type":
                for char in command.value:
                    self._check(frame, check_monitor=False)
                    keys.type(char)
            else:
                pointer.position = command.point
                # A hover can uncover a new target before the click.
                if pointer.position != command.point:
                    raise RuntimeError(_STALE)
                self._check_target(command)
                self._check_cancelled()
                if command.kind == "scroll":
                    pointer.scroll(*command.wheels)
                elif command.kind in ("click", "double_click"):
                    count = 2 if command.kind == "double_click" else 1
                    pointer.click(mouse.Button[command.value], count)
