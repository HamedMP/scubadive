"""Scubadive Live for Windows and Linux. Only the GUI thread handles widgets."""

import asyncio
import sys
import threading
import time
from pathlib import Path

from PySide6.QtCore import QObject, QPointF, QRectF, QSettings, Qt, QTimer, Signal
from PySide6.QtGui import QColor, QIcon, QImage, QPainter, QPen
from PySide6.QtWidgets import (
    QApplication,
    QCheckBox,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QMessageBox,
    QPlainTextEdit,
    QPushButton,
    QVBoxLayout,
    QWidget,
)

from session import Notes, Session

PREF = "locations-v1"


def valid_key(key):
    return (
        isinstance(key, str)
        and 0 < len(key) <= 1024
        and key.isascii()
        and key.isprintable()
        and " " not in key
    )


def label(text=""):
    widget = QLabel()
    widget.setTextFormat(Qt.TextFormat.PlainText)
    widget.setWordWrap(True)
    widget.setText(text)
    return widget


class Call(QObject):
    changed = Signal(str, object)
    question = Signal(str, str, object, object)
    saved = Signal(list)
    finished = Signal(str)

    def __init__(self):
        super().__init__()
        self.stop_requested = threading.Event()
        self.loop = None
        self.session = None
        self.message = "Live couldn’t start. Check your devices."

    def notify(self, kind, value):
        if kind == "ended":
            self.message = value
        else:
            self.changed.emit(kind, value)

    async def confirm(self, title, detail, image=None):
        answer = self.loop.create_future()
        self.question.emit(title, detail, answer, image)
        return await answer

    def schedule(self, callback):
        if self.loop:
            try:
                self.loop.call_soon_threadsafe(callback)
            except RuntimeError:
                pass  # The worker has already exited.

    def decide(self, answer, allowed):
        def resolve():
            if not answer.done() and not self.stop_requested.is_set():
                answer.set_result(allowed)

        self.schedule(resolve)

    def stop(self):
        self.stop_requested.set()
        self.schedule(lambda: self.session.stop())

    def work(self, supplied, screen, notes, use_saved, remember):
        # Empty the thread argument immediately so it cannot retain the key
        # for the whole call. A loaded credential stays in this worker.
        key = supplied.pop()

        async def run():
            nonlocal key
            self.session = Session(
                screen, notes, self.notify, self.confirm, self.saved.emit
            )
            self.loop = asyncio.get_running_loop()
            if self.stop_requested.is_set():
                return
            active = self.session.run(key)
            del key
            await active

        try:
            if self.stop_requested.is_set():
                return
            if use_saved or remember:
                try:
                    import vault

                    if use_saved:
                        key = vault.load()
                        if not valid_key(key):
                            raise ValueError
                    else:
                        vault.save(key)
                except Exception:  # noqa: BLE001 - never expose credential diagnostics
                    self.message = (
                        "Couldn’t load the saved key. Unlock your system keyring or enter a key."
                        if use_saved
                        else "Couldn’t save the key. Unlock your system keyring or uncheck Remember. Live didn’t start."
                    )
                    return
                if self.stop_requested.is_set():
                    self.message = "Live didn’t start."
                    return
                self.notify("connecting", "")
            asyncio.run(run())
        except Exception:  # noqa: BLE001 - shield device and transport failures at GUI boundary
            # Never include transport errors, headers or model content in logs.
            self.message = "Live stopped unexpectedly."
        finally:
            self.finished.emit(self.message)


class Targets(QWidget):
    """Render the approved JPEG with numbered pointers, in screenshot coordinates."""

    def __init__(self, image):
        super().__init__()
        self.image = QImage.fromData(image.jpeg)
        self.markers = image.markers
        self.setMinimumSize(240, 150)
        self.setAccessibleName("Primary screen with numbered action targets")

    def paintEvent(self, event):
        if self.image.isNull():
            return
        painter = QPainter(self)
        painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform)
        painter.setRenderHint(QPainter.RenderHint.Antialiasing)
        scale = min(
            self.width() / self.image.width(), self.height() / self.image.height()
        )
        area = QRectF(0, 0, self.image.width() * scale, self.image.height() * scale)
        area.moveCenter(QRectF(self.rect()).center())
        painter.drawImage(area, self.image)
        font = painter.font()
        font.setPixelSize(14)
        font.setBold(True)
        painter.setFont(font)
        blue, white = QColor("#064bb3"), QColor("#ffffff")
        # Offset labels so they don't hide the clicked pixels. Fan out
        # repeated targets and keep labels inside the widget at the edges.
        used = []
        for number, x, y in self.markers:
            target = area.topLeft() + QPointF((x + 0.5) * scale, (y + 0.5) * scale)
            choices = (
                target + QPointF(dx, dy)
                for dy in (-24, 24, -54, 54, -84, 84)
                for dx in (22, -22, 52, -52, 82, -82)
            )
            point = next(
                (
                    p
                    for p in choices
                    if 14 <= p.x() <= self.width() - 14
                    and 14 <= p.y() <= self.height() - 14
                    and all((p - other).manhattanLength() >= 30 for other in used)
                ),
                target,
            )
            used.append(point)
            for color, width in [(white, 5), (blue, 2)]:
                painter.setPen(QPen(color, width))
                painter.drawLine(target, point)
            painter.setBrush(blue)
            painter.setPen(QPen(white, 2))
            painter.drawEllipse(target, 4, 4)
            painter.drawEllipse(point, 12, 12)
            painter.drawText(
                QRectF(point.x() - 12, point.y() - 12, 24, 24),
                Qt.AlignmentFlag.AlignCenter,
                str(number),
            )
        painter.end()


class Review(QWidget):
    def __init__(self, owner, title, detail, answer, image=None):
        flags = Qt.WindowType
        super().__init__(
            owner,
            flags.Tool | flags.WindowStaysOnTopHint | flags.WindowDoesNotAcceptFocus,
        )
        self.setAttribute(Qt.WidgetAttribute.WA_ShowWithoutActivating)
        self.answer = answer
        self.call = owner.call
        self.setWindowTitle("Scubadive • Approval")
        layout = QVBoxLayout(self)
        layout.addWidget(label(title))
        self.targets = None
        self.expires = None
        if image is not None:
            self.targets = Targets(image)
            layout.addWidget(self.targets, 1)
            self.expires = image.expires
            self.expiry = QTimer(self)
            self.expiry.setSingleShot(True)
            self.expiry.setTimerType(Qt.TimerType.PreciseTimer)
            self.expiry.timeout.connect(lambda: self.resolve(False))
            self.expiry.start(max(0, int(1000 * (image.expires - time.monotonic()))))
        preview = QPlainTextEdit()
        preview.setReadOnly(True)
        preview.setPlainText(detail)
        layout.addWidget(preview)
        buttons = QHBoxLayout()
        layout.addLayout(buttons)
        for text, value in [("Decline", False), ("Allow once", True)]:
            button = QPushButton(text)
            button.setFocusPolicy(Qt.FocusPolicy.NoFocus)
            button.clicked.connect(
                lambda checked=False, allow=value: self.resolve(allow)
            )
            buttons.addWidget(button)
        if self.targets is not None:
            space = self.screen().availableGeometry()
            preview.setFixedHeight(min(144, 30 + 22 * len(detail.splitlines())))
            self.resize(
                min(880, int(space.width() * 0.9)), min(700, int(space.height() * 0.85))
            )
        else:
            self.resize(450, 270)

    def resolve(self, allowed):
        if self.answer is not None:
            self.hide()
            if self.targets is not None:
                self.expiry.stop()
                allowed = (
                    allowed
                    and not self.targets.image.isNull()
                    and time.monotonic() < self.expires
                )
                self.targets.image = QImage()
            self.call.decide(self.answer, allowed)
            self.answer = None
            self.deleteLater()

    def closeEvent(self, event):
        self.resolve(False)
        event.accept()


class Window(QWidget):
    key_removed = Signal(bool)

    def __init__(self):
        super().__init__()
        self.call = None
        self.review = None
        self.closing = False
        self.forgetting = False
        self.key_removed.connect(self.removal_done)
        self.setWindowTitle("Scubadive Live")
        root = Path(__file__).resolve().parent
        badge = (
            root / "badge.png"
            if getattr(sys, "frozen", False)
            else root.parent / "web/shots/badge.png"
        )
        self.setWindowIcon(QIcon(str(badge)))
        self.setObjectName("scubadive")
        self.setStyleSheet("""
            QWidget#scubadive {
                background: qlineargradient(x1:0,y1:0,x2:0,y2:1,stop:0 #73c5ff,stop:0.34 #e6f4fe,stop:1 #f5fbff);
            }
            QLabel, QCheckBox, QLineEdit, QPushButton { color: #0b2545; }
            QLineEdit, QPushButton {
                background: white; border: 1px solid #aacde6; border-radius: 12px; padding: 6px 12px;
            }
            QLineEdit { selection-background-color: #0b2545; selection-color: white; }
            QPushButton:hover { background: #d3ecff; }
            QPushButton#start { background: #0b2545; color: white; font-weight: bold; border-radius: 20px; }
            QPushButton#start:hover { background: #174978; }
            QPushButton:disabled { background: #e6eef7; color: #536781; }
            QLineEdit:focus, QPushButton:focus, QCheckBox:focus { outline: 2px solid #075da4; }
        """)
        self.setMinimumWidth(420)
        self.resize(480, 590)
        body = QVBoxLayout(self)
        body.setSpacing(12)
        body.setContentsMargins(26, 24, 26, 24)
        heading = label("Scubadive Live")
        heading.setStyleSheet("font-size: 26px; font-weight: 650")
        title = QHBoxLayout()
        logo = QLabel()
        logo.setPixmap(self.windowIcon().pixmap(38, 38))
        title.addWidget(logo)
        title.addWidget(heading, 1)
        body.addLayout(title)
        self.status = label("Talk to GPT-Live 1.2 • Headphones recommended")
        body.addWidget(self.status)
        self.setup = QWidget()
        form = QVBoxLayout(self.setup)
        form.setContentsMargins(0, 0, 0, 0)
        self.key = QLineEdit()
        self.key.setPlaceholderText("OpenAI API key for this call")
        self.key.setEchoMode(QLineEdit.EchoMode.Password)
        self.key.setMaxLength(1024)
        self.key.setAccessibleName("OpenAI API key")
        form.addWidget(self.key)
        self.remember = QCheckBox("Remember this key in secure system storage")
        self.remember.setToolTip(
            "Start Live saves this key and replaces any previously saved key."
        )
        form.addWidget(self.remember)
        storage = QHBoxLayout()
        self.use_saved = QCheckBox("Use saved key")
        self.use_saved.toggled.connect(self.select_saved)
        storage.addWidget(self.use_saved)
        storage.addStretch()
        self.forget_key = QPushButton("Forget saved key…")
        self.forget_key.clicked.connect(self.remove_key)
        storage.addWidget(self.forget_key)
        form.addLayout(storage)
        self.screen = QCheckBox("Share primary screen and review actions")
        self.memory = QCheckBox("Allow location hints on this device")
        form.addWidget(
            label(
                "Even in voice-only calls, you can ask to open a blank browser page. Each launch needs your approval."
            )
        )
        form.addWidget(self.screen)
        form.addWidget(
            label(
                "Shares full display video and screenshots with OpenAI. Each input batch needs your approval."
            )
        )
        form.addWidget(self.memory)
        self.forget = QPushButton("Forget all location hints")
        self.forget.clicked.connect(lambda: self.save([]))
        form.addWidget(self.forget)
        self.cost = label(
            "Start sends your microphone to OpenAI. Up to 10 minutes at $0.05/min for audio or $0.07/min with video, plus delegated work. Muting keeps the call running."
        )
        form.addWidget(self.cost)
        body.addWidget(self.setup)
        self.heard, self.reply = label(), label()
        body.addWidget(self.heard)
        body.addWidget(self.reply)
        body.addStretch()
        buttons = QHBoxLayout()
        body.addLayout(buttons)
        self.start = QPushButton("Start Live")
        self.start.setObjectName("start")
        self.start.clicked.connect(self.begin)
        self.mute = QPushButton("Mute")
        self.mute.clicked.connect(self.toggle)
        self.stop = QPushButton("End Live")
        self.stop.clicked.connect(self.end)
        for button in (self.start, self.mute, self.stop):
            button.setMinimumHeight(40)
            buttons.addWidget(button)
        self.controls(False)

    def controls(self, active):
        self.setup.setVisible(not active)
        self.start.setVisible(not active)
        self.stop.setVisible(active)
        self.stop.setEnabled(active)
        self.mute.setVisible(active)
        self.mute.setEnabled(False)
        self.mute.setText("Mute")
        self.forget.setVisible(QSettings().contains(PREF))
        self.heard.clear()
        self.reply.clear()

    def save(self, values):
        settings = QSettings()
        if values:
            settings.setValue(PREF, values)
        else:
            settings.remove(PREF)
        settings.sync()
        self.forget.setVisible(settings.contains(PREF))
        if settings.status() != QSettings.Status.NoError:
            self.status.setText("Couldn’t update saved locations.")

    def select_saved(self, enabled):
        if enabled:
            self.key.setText("")
            self.remember.setChecked(False)
        self.remember.setEnabled(not enabled)
        self.key.setEnabled(not enabled)
        self.key.setPlaceholderText(
            "Saved key • loaded when you start"
            if enabled
            else "OpenAI API key for this call"
        )

    def remove_key(self):
        if self.call or self.forgetting:
            return
        buttons = QMessageBox.StandardButton
        if (
            QMessageBox.question(
                self,
                "Forget saved key?",
                "Remove the saved OpenAI API key from this device?",
                buttons.Yes | buttons.No,
                buttons.No,
            )
            != buttons.Yes
        ):
            return
        self.forgetting = True
        self.start.setEnabled(False)
        self.setup.setEnabled(False)
        self.status.setText("Removing saved key…")

        def forget():
            try:
                import vault

                vault.forget()
            except Exception:  # noqa: BLE001 - keep OS errors private
                self.key_removed.emit(False)
            else:
                self.key_removed.emit(True)

        threading.Thread(target=forget).start()

    def removal_done(self, success):
        self.forgetting = False
        self.start.setEnabled(True)
        self.setup.setEnabled(True)
        if success:
            self.use_saved.setChecked(False)
            self.status.setText("Saved key removed from this device.")
        else:
            self.status.setText(
                "Couldn’t remove the saved key. Check your system keyring."
            )
        if self.closing:
            self.close()

    def begin(self):
        if self.call or self.forgetting:
            return
        key = self.key.text().strip()
        self.key.setText("")
        use_saved = self.use_saved.isChecked()
        remember = self.remember.isChecked() and not use_saved
        if not use_saved and not valid_key(key):
            self.status.setText("Enter your OpenAI API key.")
            return
        self.call = call = Call()
        call.changed.connect(self.update_call)
        call.question.connect(self.ask)
        call.saved.connect(self.save)
        call.finished.connect(self.done)
        notes = (
            Notes(QSettings().value(PREF, [], type=list))
            if self.memory.isChecked()
            else None
        )
        self.controls(True)
        self.status.setText(
            "Loading saved key…"
            if use_saved
            else "Saving key…"
            if remember
            else "Connecting…"
        )
        threading.Thread(
            target=call.work,
            args=([key], self.screen.isChecked(), notes, use_saved, remember),
        ).start()

    def toggle(self):
        if self.call:
            self.mute.setEnabled(False)
            call = self.call
            call.schedule(lambda: call.session.toggle())

    def ask(self, title, detail, answer, image=None):
        if (
            self.call
            and not self.call.stop_requested.is_set()
            and self.stop.isEnabled()
        ):
            self.review = Review(self, title, detail, answer, image)
            if image is not None and (
                self.review.targets.image.isNull() or image.expires <= time.monotonic()
            ):
                self.review.resolve(False)
                return
            self.review.show()

    def update_call(self, kind, value):
        if kind == "ending":
            self.end()
        if not self.stop.isEnabled():
            return
        if kind == "connecting":
            self.status.setText("Connecting…")
        elif kind in ("connected", "mute"):
            self.mute.setEnabled(True)
            self.mute.setText("Unmute" if value else "Mute")
            status = "Muted • Still connected" if value else "Listening"
            if self.screen.isChecked():
                status += " • Sharing primary screen"
            self.status.setText(status)
        elif kind == "input":
            self.heard.setText("You  " + value)
        elif kind == "output":
            self.reply.setText("Scubadive  " + value)

    def end(self):
        if self.call:
            self.call.stop()
            self.stop.setEnabled(False)
            self.mute.setEnabled(False)
            self.status.setText("Ending Live…")
            if self.review and self.review.answer is not None:
                self.review.resolve(False)
            self.review = None

    def done(self, message):
        self.end()
        self.call = None
        self.use_saved.setChecked(False)
        self.remember.setChecked(False)
        self.screen.setChecked(False)
        self.memory.setChecked(False)
        self.controls(False)
        self.status.setText(message)
        if self.closing:
            self.close()

    def closeEvent(self, event):
        if self.call or self.forgetting:
            self.closing = True
            self.end()
            event.ignore()
        else:
            event.accept()


if __name__ == "__main__":
    app = QApplication(sys.argv)
    app.setOrganizationName("Scubadive")
    app.setApplicationName("Scubadive Live")
    window = Window()
    window.show()
    if "--self-test" in sys.argv:
        window.begin()
        assert window.call is None and not window.screen.isChecked()
        assert window.key.echoMode() == QLineEdit.EchoMode.Password
        QTimer.singleShot(100, window.close)
    sys.exit(app.exec())
