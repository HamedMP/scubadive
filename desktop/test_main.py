"""Offscreen Qt integration with the real Call worker and a device-free Session."""

import asyncio
import io
import sys
import threading
import time
from types import SimpleNamespace
from unittest.mock import Mock, call

import pytest
from PIL import Image
from PySide6.QtCore import QEvent, QSettings, Qt
from PySide6.QtWidgets import QApplication, QLineEdit, QPlainTextEdit, QPushButton

import main
from driver import ApprovalImage


@pytest.fixture(scope="module")
def app():
    instance = QApplication.instance() or QApplication(
        ["test", "-platform", "offscreen"]
    )
    assert instance.platformName() == "offscreen"
    previous = instance.quitOnLastWindowClosed()
    instance.setQuitOnLastWindowClosed(False)
    yield instance
    instance.setQuitOnLastWindowClosed(previous)


def wait_for(predicate):
    deadline = time.monotonic() + 3
    while True:
        QApplication.processEvents()
        QApplication.sendPostedEvents(None, QEvent.Type.DeferredDelete)
        if predicate():
            return
        if time.monotonic() > deadline:
            pytest.fail("Timed out waiting for Qt and the test worker")
        time.sleep(0.005)


@pytest.fixture
def gui(app, monkeypatch, tmp_path):
    class Settings(QSettings):
        def __init__(self):
            super().__init__(str(tmp_path / "test.ini"), QSettings.Format.IniFormat)
            self.setFallbacksEnabled(False)

    state = SimpleNamespace(
        settings=Settings,
        vault=Mock(),
        workers=[],
        sessions=[],
        opened=threading.Event(),
        ask=False,
        image=None,
        replies=[],
        crash=threading.Event(),
        finish=threading.Event(),
    )

    class FakeSession:
        def __init__(self, screen, notes, notify, approve, save):
            self.screen, self.notes = screen, notes
            self.notify, self.approve, self.save = notify, approve, save
            self.stopped = self.muted = False
            self.thread = threading.current_thread()
            state.workers.append(self.thread)
            state.sessions.append(self)

        def stop(self):
            assert threading.current_thread() is self.thread
            self.stopped = True

        def toggle(self):
            assert threading.current_thread() is self.thread
            self.muted = not self.muted
            self.notify("mute", self.muted)

        async def run(self, value):
            state.opened.set()
            assert value == "offline"
            self.notify("connected", "")
            self.notify("input", "<b>hello</b>")
            self.notify("output", "<img src='disabled'>")
            pending = None
            if state.ask:
                pending = asyncio.create_task(
                    self.approve("Review", "<b>sample</b>", state.image)
                )
            try:
                # The deadline also bounds teardown when an assertion fails.
                async with asyncio.timeout(6):
                    while not self.stopped and not state.finish.is_set():
                        if state.crash.is_set():
                            raise RuntimeError("private diagnostic")
                        if pending and pending.done():
                            allowed = pending.result()
                            state.replies.append(allowed)
                            if self.notes is not None and allowed:
                                self.save(["Approved location"])
                            pending = None
                        await asyncio.sleep(0.005)
                self.notify("ending", "")
                self.notify("ended", "Offline session ended")
            finally:
                if pending:
                    pending.cancel()
                    await asyncio.gather(pending, return_exceptions=True)

    monkeypatch.setitem(sys.modules, "vault", state.vault)
    monkeypatch.setattr(main, "Session", FakeSession)
    monkeypatch.setattr(main, "QSettings", Settings)
    window = state.window = main.Window()
    window.show()
    try:
        yield state
    finally:
        state.finish.set()
        window.close()
        wait_for(
            lambda: (
                window.call is None
                and not window.forgetting
                and not any(t.is_alive() for t in state.workers)
            )
        )
        window.deleteLater()
        QApplication.sendPostedEvents(None, QEvent.Type.DeferredDelete)


def start(gui, *, screen=False, memory=False, review=False):
    window = gui.window
    gui.ask = review
    window.screen.setChecked(screen)
    window.memory.setChecked(memory)
    window.key.setText("  offline  ")
    window.start.click()
    assert window.key.text() == ""
    assert window.call and window.stop.isVisible() and not window.setup.isVisible()
    wait_for(lambda: window.mute.isEnabled() and window.reply.text())
    if review:
        wait_for(lambda: window.review is not None)
    worker = gui.sessions[-1]
    assert worker.thread is not threading.current_thread()
    assert worker.screen == screen
    assert (worker.notes is not None) == memory
    return worker


def test_defaults_and_invalid_input_do_not_start_worker(gui):
    window = gui.window
    assert window.key.echoMode() == QLineEdit.EchoMode.Password
    assert not window.screen.isChecked() and not window.memory.isChecked()
    assert not window.forget.isVisible() and window.start.isVisible()
    for invalid in ("", " ", "two words", "é"):
        window.key.setText(invalid)
        window.start.click()
        assert not window.key.text() and window.call is None
        assert "API key" in window.status.text()
    assert gui.sessions == [] and not gui.settings().allKeys()


def test_live_controls_plain_text_and_teardown(gui):
    window = gui.window
    worker = start(gui)
    assert window.status.text() == "Listening"
    assert window.heard.textFormat() == Qt.TextFormat.PlainText
    assert window.reply.textFormat() == Qt.TextFormat.PlainText
    assert "<b>hello</b>" in window.heard.text()
    assert "<img" in window.reply.text()
    for action, muted in (("Unmute", True), ("Mute", False)):
        window.mute.click()
        wait_for(
            lambda action=action: (
                window.mute.isEnabled() and window.mute.text() == action
            )
        )
        assert worker.muted == muted
    window.stop.click()
    assert not window.stop.isEnabled() and not window.mute.isEnabled()
    wait_for(lambda: window.call is None)
    assert worker.stopped
    assert window.status.text() == "Offline session ended"
    assert window.setup.isVisible() and window.start.isVisible()
    assert not window.heard.text() and not window.reply.text()
    assert not gui.settings().allKeys()


@pytest.mark.parametrize("decision", ["Allow once", "Decline", "close"])
def test_review_is_plain_text_and_decides_once(gui, decision):
    window = gui.window
    start(gui, screen=True, review=True)
    assert "Sharing primary screen" in window.status.text()
    review = window.review
    assert review.isVisible()
    assert review.windowFlags() & Qt.WindowType.WindowDoesNotAcceptFocus
    assert review.testAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating)
    preview = review.findChild(QPlainTextEdit)
    assert preview.isReadOnly() and preview.toPlainText() == "<b>sample</b>"
    if decision == "close":
        review.close()
    else:
        buttons = {button.text(): button for button in review.findChildren(QPushButton)}
        buttons[decision].click()
    review.resolve(decision != "Allow once")
    wait_for(lambda: gui.replies)
    assert gui.replies == [decision == "Allow once"]
    window.stop.click()
    wait_for(lambda: window.call is None)
    assert not window.screen.isChecked() and window.review is None


def test_location_opt_in_save_forget_and_reconnect(gui):
    window = gui.window
    window.save(["Previous location"])
    worker = start(gui, memory=True, review=True)
    assert worker.notes.values == ["Previous location"]
    for button in window.review.findChildren(QPushButton):
        if button.text() == "Allow once":
            button.click()
            break
    wait_for(
        lambda: gui.settings().value(main.PREF, [], type=list) == ["Approved location"]
    )
    window.stop.click()
    wait_for(lambda: window.call is None)
    assert not window.memory.isChecked() and window.forget.isVisible()
    assert gui.settings().allKeys() == [main.PREF]
    assert start(gui).notes is None
    window.stop.click()
    wait_for(lambda: window.call is None)
    window.forget.click()
    assert not gui.settings().allKeys() and not window.forget.isVisible()


@pytest.mark.parametrize("mode", ["stop", "close", "remote", "failure"])
def test_teardown_dismisses_unanswered_review(gui, mode):
    window = gui.window
    start(gui, screen=True, review=True)
    answer = window.review.answer
    if mode == "stop":
        window.stop.click()
    elif mode == "close":
        assert not window.close()  # close is deferred while the worker is active
    elif mode == "remote":
        gui.finish.set()
    else:
        gui.crash.set()
    wait_for(lambda: window.call is None)
    assert not gui.replies and answer.done()
    assert window.review is None
    assert not any(
        isinstance(w, main.Review) and w.isVisible()
        for w in QApplication.topLevelWidgets()
    )
    assert window.isVisible() == (mode != "close")
    assert not window.screen.isChecked()
    assert "private diagnostic" not in window.status.text()
    if mode == "failure":
        assert "unexpectedly" in window.status.text()


def test_stop_before_worker_opens_does_not_run_session(gui, monkeypatch):
    def delayed_start(thread):
        delayed.append(thread)

    delayed = []
    window = gui.window
    with monkeypatch.context() as patch:
        patch.setattr(threading.Thread, "start", delayed_start)
        window.key.setText("offline")
        window.start.click()
        window.stop.click()
    assert len(delayed) == 1
    delayed[0].start()
    wait_for(lambda: window.call is None and not delayed[0].is_alive())
    assert not gui.opened.is_set() and window.review is None
    assert not gui.replies and not gui.settings().allKeys()


def test_shutdown_ignores_late_notifications(gui):
    window = gui.window
    start(gui)
    window.stop.click()
    window.update_call("connected", "")
    window.update_call("input", "late text")
    window.ask("Late", "Ignore this", None)
    assert window.review is None and not window.mute.isEnabled()
    assert "late text" not in window.heard.text()
    wait_for(lambda: window.call is None)


def test_screenshot_preview_draws_markers_and_clears_on_end(gui):
    stream = io.BytesIO()
    Image.new("RGB", (1440, 900), "white").save(stream, "JPEG")
    gui.image = ApprovalImage(
        stream.getvalue(),
        ((1, 720, 450), (2, 720, 450), (3, 0, 0)),
        time.monotonic() + 20,
    )
    start(gui, screen=True, review=True)
    review = gui.window.review
    targets = review.targets
    assert targets.image.width() == 1440 and targets.image.height() == 900
    assert targets.markers == gui.image.markers
    drawn = targets.grab().toImage()
    center = drawn.pixelColor(drawn.width() // 2, drawn.height() // 2)
    assert center.blue() > center.red()
    gui.window.stop.click()
    assert targets.image.isNull()
    wait_for(lambda: gui.window.call is None)
    assert not gui.settings().allKeys()


def test_expired_image_refuses_approval(gui):
    stream = io.BytesIO()
    Image.new("RGB", (600, 400), "white").save(stream, "JPEG")
    gui.image = ApprovalImage(stream.getvalue(), (), time.monotonic() - 1)
    start(gui, screen=True, review=True)
    wait_for(lambda: gui.replies)
    assert gui.replies == [False]


def test_one_call_never_touches_vault(gui):
    window = gui.window
    assert not window.remember.isChecked() and not window.use_saved.isChecked()
    start(gui)
    window.stop.click()
    wait_for(lambda: window.call is None)
    assert not gui.vault.mock_calls and not gui.settings().allKeys()


def test_explicit_save_then_load_keeps_key_out_of_gui_and_settings(gui):
    window = gui.window
    threads = []

    def save(value):
        assert value == "offline"
        threads.append(threading.current_thread())

    def load():
        threads.append(threading.current_thread())
        return "offline"

    gui.vault.save.side_effect = save
    gui.vault.load.side_effect = load
    window.remember.setChecked(True)
    start(gui)
    assert gui.vault.mock_calls == [call.save("offline")]
    window.stop.click()
    wait_for(lambda: window.call is None)
    assert not window.remember.isChecked()
    window.key.setText("discard")
    window.remember.setChecked(True)
    window.use_saved.setChecked(True)
    assert not window.key.text() and not window.key.isEnabled()
    assert not window.remember.isChecked() and not window.remember.isEnabled()
    assert gui.vault.mock_calls == [call.save("offline")]
    window.start.click()
    wait_for(lambda: window.mute.isEnabled())
    assert gui.vault.mock_calls == [call.save("offline"), call.load()]
    assert all(t is not threading.current_thread() for t in threads)
    assert len(gui.sessions) == 2 and not window.key.text()
    assert window.key.echoMode() == QLineEdit.EchoMode.Password
    window.stop.click()
    wait_for(lambda: window.call is None)
    assert not window.use_saved.isChecked() and window.key.isEnabled()
    assert not window.key.text() and not gui.settings().allKeys()


@pytest.mark.parametrize("operation", ["save", "load", "invalid"])
def test_failed_credential_operation_blocks_session(gui, operation):
    window = gui.window
    if operation == "save":
        window.remember.setChecked(True)
        window.key.setText("offline")
        gui.vault.save.side_effect = RuntimeError("private diagnostic")
    else:
        window.use_saved.setChecked(True)
        if operation == "invalid":
            gui.vault.load.return_value = "bad key"
        else:
            gui.vault.load.side_effect = RuntimeError("private diagnostic")
    window.start.click()
    wait_for(lambda: window.call is None)
    assert not gui.opened.is_set() and not gui.sessions
    assert (
        "private diagnostic" not in window.status.text()
        and "Couldn’t" in window.status.text()
    )
    assert not window.key.text() and not gui.settings().allKeys()


@pytest.mark.parametrize("operation", ["save", "load"])
def test_stop_during_unlock_never_opens_session(gui, operation):
    window = gui.window
    entered, release = threading.Event(), threading.Event()

    def unlock(*args):
        entered.set()
        release.wait(2)
        return "offline"

    if operation == "save":
        window.remember.setChecked(True)
        window.key.setText("offline")
        gui.vault.save.side_effect = unlock
    else:
        window.use_saved.setChecked(True)
        gui.vault.load.side_effect = unlock
    window.start.click()
    try:
        wait_for(entered.is_set)
        window.stop.click()
    finally:
        release.set()
    wait_for(lambda: window.call is None)
    assert not gui.sessions and not gui.settings().allKeys()


@pytest.mark.parametrize("failure", [False, True])
def test_forget_requires_confirmation_and_runs_off_thread(gui, monkeypatch, failure):
    window = gui.window
    buttons = main.QMessageBox.StandardButton
    question = Mock(side_effect=[buttons.No, buttons.Yes])
    monkeypatch.setattr(main.QMessageBox, "question", question)
    window.use_saved.setChecked(True)
    window.forget_key.click()
    assert not gui.vault.mock_calls
    entered, release = threading.Event(), threading.Event()

    def forget():
        assert threading.current_thread() is not threading.main_thread()
        entered.set()
        release.wait(2)
        if failure:
            raise RuntimeError("private diagnostic")

    gui.vault.forget.side_effect = forget
    window.forget_key.click()
    try:
        wait_for(entered.is_set)
        assert not window.start.isEnabled() and not window.setup.isEnabled()
        window.begin()
        assert window.call is None
    finally:
        release.set()
    wait_for(lambda: not window.forgetting)
    assert window.start.isEnabled() and window.setup.isEnabled()
    assert window.use_saved.isChecked() == failure
    assert "private diagnostic" not in window.status.text()
    assert ("Couldn’t" in window.status.text()) == failure
    assert gui.vault.mock_calls == [call.forget()]
    assert not gui.settings().allKeys()
