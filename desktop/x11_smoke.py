"""Offline X11 integration test. Launch directly, never against a supplied display."""

import io
import os
import secrets
import select
import socket
import struct
import subprocess
import sys
import tempfile
from contextlib import contextmanager
from pathlib import Path

_TEXT = "scubadive"
_SIZE = (960, 540)


def _editor():
    # A separate PID exercises the driver's refusal to type into its own app.
    from PySide6.QtCore import QTimer
    from PySide6.QtWidgets import QApplication, QLineEdit

    app = QApplication([])
    line = QLineEdit()
    line.setGeometry(100, 100, 600, 80)
    line.setStyleSheet("background: white; color: black; font-size: 32px")
    line.show()
    line.setFocus()

    def changed(text):
        if text == _TEXT:
            QTimer.singleShot(100, lambda: print(text, flush=True))

    line.textChanged.connect(changed)
    QTimer.singleShot(100, lambda: print(int(line.winId()), flush=True))
    QTimer.singleShot(30000, app.quit)
    app.exec()


@contextmanager
def _child(*args):
    with subprocess.Popen(
        args,
        cwd=Path(__file__).resolve().parent,
        stdout=subprocess.PIPE,
        stdin=subprocess.DEVNULL,
    ) as proc:
        try:
            yield proc
        finally:
            proc.terminate()
            try:
                proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                proc.kill()


def _read(proc):
    if not select.select([proc.stdout], [], [], 10)[0]:
        raise TimeoutError(f"{proc.args[0]} did not respond")
    result = proc.stdout.readline().strip()
    if not result or proc.poll() is not None:
        raise RuntimeError(f"{proc.args[0]} stopped unexpectedly")
    return result.decode("ascii")


def _exercise(server, child):
    from PIL import Image
    from Xlib import X, display

    from driver import Driver

    window_id = int(_read(child))
    connection = display.Display()
    try:
        # Xvfb has no window manager to assign keyboard focus.
        window = connection.create_resource_object("window", window_id)
        window.set_input_focus(X.RevertToParent, X.CurrentTime)
        connection.sync()
        driver = Driver()
        if driver._focus() != (window_id, child.pid):
            raise RuntimeError("The synthetic editor is not focused")
        before = driver.screenshot()
        actions = [{"type": "type", "text": _TEXT}]
        # Approve only the exact fixed test string, on this child window.
        if driver.describe(actions) != 'Type "scubadive"':
            raise RuntimeError("Unexpected approval preview")
        if server.poll() is not None or child.poll() is not None:
            raise RuntimeError("The isolated display or editor exited")
        driver.execute(actions)
        if _read(child) != _TEXT:
            raise RuntimeError(
                "The synthetic editor did not receive the approved input"
            )
        after = driver.screenshot()
        if before == after:
            raise RuntimeError("The captured editor did not change")
        for jpeg in (before, after):
            with Image.open(io.BytesIO(jpeg)) as image:
                if (
                    image.format != "JPEG"
                    or image.size != _SIZE
                    or len(jpeg) > 130 * 1024
                ):
                    raise RuntimeError("Unexpected desktop image format or size")
                image.load()
    finally:
        connection.close()


def main():
    if sys.platform != "linux":
        raise SystemExit("This smoke test requires Linux with Xvfb.")
    for key in (
        "DISPLAY",
        "WAYLAND_DISPLAY",
        "XAUTHORITY",
        "XAUTHLOCALHOSTNAME",
        "SESSION_MANAGER",
        "PYNPUT_BACKEND_KEYBOARD",
        "PYNPUT_BACKEND_MOUSE",
    ):
        os.environ.pop(key, None)
    with tempfile.TemporaryDirectory() as directory:
        auth = Path(directory) / "Xauthority"
        # FamilyLocal with an empty display number matches the private server
        # chosen by -displayfd. The cookie is never passed on the command line.
        fields = (
            socket.gethostname().encode(),
            b"",
            b"MIT-MAGIC-COOKIE-1",
            secrets.token_bytes(16),
        )
        auth.write_bytes(
            struct.pack(">H", 256)
            + b"".join(struct.pack(">H", len(f)) + f for f in fields)
        )
        os.environ.update(
            XAUTHORITY=str(auth),
            XDG_RUNTIME_DIR=directory,
            XDG_SESSION_TYPE="x11",
            QT_QPA_PLATFORM="xcb",
            PYNPUT_BACKEND="xorg",
            DBUS_SESSION_BUS_ADDRESS="disabled:",
        )
        with _child(
            "Xvfb",
            "-displayfd",
            "1",
            "-nolisten",
            "tcp",
            "-auth",
            str(auth),
            "-noreset",
            "-screen",
            "0",
            f"{_SIZE[0]}x{_SIZE[1]}x24",
        ) as server:
            number = _read(server)
            if not number.isdecimal():
                raise RuntimeError("Xvfb did not allocate a private display")
            os.environ["DISPLAY"] = f":{number}"
            with _child(
                sys.executable, "-c", "from x11_smoke import _editor; _editor()"
            ) as child:
                _exercise(server, child)
    print("Private Xvfb verified approved typing and before/after JPEG captures.")


if __name__ == "__main__":
    main()
