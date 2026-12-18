"""One GPT-Live peer, using the system audio defaults and opt-in primary display."""

import asyncio
import json
import time
from collections import deque
from collections.abc import Callable
from contextlib import suppress
from fractions import Fraction

import aiohttp
import av
from aiortc import (
    AudioStreamTrack,
    RTCConfiguration,
    RTCPeerConnection,
    RTCRtpSender,
    RTCSessionDescription,
    VideoStreamTrack,
)
from aiortc.mediastreams import MediaStreamError
from aiortc.sdp import SessionDescription

_ENDPOINT = "https://api.openai.com/v1/live/sessions"
_DEFAULT_LIMIT = 65536
_LOCAL_LIMIT = 220 * 1024


def _message_limit(answer: str) -> int:
    # RFC 8841: missing max-message-size means 64 KiB, zero means unbounded.
    for section in SessionDescription.parse(answer).media:
        if section.kind == "application" and section.sctpCapabilities is not None:
            maximum = section.sctpCapabilities.maxMessageSize
            return min(maximum or _LOCAL_LIMIT, _LOCAL_LIMIT)
    return _DEFAULT_LIMIT


def encode_event(event: dict) -> str:
    # ASCII escaping keeps the character and UTF-8 byte lengths identical.
    return json.dumps(event, ensure_ascii=True, separators=(",", ":"))


class _Voice(AudioStreamTrack):
    """Bounded handoff between PortAudio's callback threads and the asyncio loop."""

    def __init__(self, fail):
        super().__init__()
        self.fail = fail
        self.incoming = deque(maxlen=4)
        self.outgoing = deque(maxlen=16)
        self.tail = b""
        self.muted = False
        self.generation = 0
        self.callback_generation = 0
        self.pts = 0
        self.streams = []
        self.active = asyncio.Event()

    def open(self):
        try:
            import sounddevice as sd
        except (ImportError, OSError):
            raise RuntimeError(
                "PortAudio is missing. On Linux install libportaudio2."
            ) from None
        try:
            mic = sd.query_devices(kind="input")
            speaker = sd.query_devices(kind="output")
            self.rate = int(mic["default_samplerate"])
            self.output_rate = int(speaker["default_samplerate"])
            self.channels = min(2, speaker["max_output_channels"])
            self.streams.append(
                sd.RawInputStream(
                    samplerate=self.rate,
                    blocksize=self.rate // 50,
                    channels=1,
                    dtype="int16",
                    callback=self.capture,
                )
            )
            self.streams.append(
                sd.RawOutputStream(
                    samplerate=self.output_rate,
                    blocksize=self.output_rate // 50,
                    channels=self.channels,
                    dtype="int16",
                    callback=self.play,
                )
            )
        except (sd.PortAudioError, ValueError, OSError):
            self.stop()
            raise RuntimeError(
                "Check your microphone, speakers and microphone permissions."
            ) from None

    def activate(self):
        if self.readyState == "live" and not self.active.is_set():
            for stream in self.streams:
                stream.start()
            self.active.set()

    def capture(self, data, frames, timing, status):
        # Drop a block straddling unmute and invalidate any old queued speech.
        token = self.generation
        silent = self.muted or token != self.callback_generation
        self.callback_generation = token
        self.incoming.append((token, bytes(frames * 2) if silent else bytes(data)))

    def mute(self, value):
        if self.muted != value:
            self.muted = value
            self.generation += 1
            self.incoming.clear()

    async def recv(self):
        await self.active.wait()
        deadline = time.monotonic() + 3
        while self.readyState == "live":
            if self.incoming:
                token, pcm = self.incoming.popleft()
                if token != self.generation:
                    continue
                frame = av.AudioFrame(
                    format="s16", layout="mono", samples=len(pcm) // 2
                )
                frame.planes[0].update(pcm)
                frame.sample_rate = self.rate
                frame.time_base = Fraction(1, self.rate)
                frame.pts = self.pts
                self.pts += frame.samples
                return frame
            if time.monotonic() >= deadline:
                self.fail("Microphone stopped responding.")
                break
            await asyncio.sleep(0.004)
        raise MediaStreamError

    async def listen(self, track):
        await self.active.wait()
        try:
            converter = av.AudioResampler(
                format="s16",
                layout="mono" if self.channels == 1 else "stereo",
                rate=self.output_rate,
            )
            while self.readyState == "live":
                frame = await track.recv()
                if self.readyState != "live":
                    return
                for packet in converter.resample(frame):
                    # An AV plane may include padding after the last sample.
                    size = packet.samples * self.channels * 2
                    self.outgoing.append(bytes(packet.planes[0])[:size])
        except (MediaStreamError, av.FFmpegError, ValueError, OSError):
            if self.readyState == "live":
                self.fail("Speaker playback or the incoming audio stream stopped.")

    def play(self, output, frames, timing, status):
        offset = 0
        while offset < len(output):
            if not self.tail:
                if not self.outgoing:
                    output[offset:] = bytes(len(output) - offset)
                    break
                self.tail = self.outgoing.popleft()
            count = min(len(self.tail), len(output) - offset)
            output[offset : offset + count] = self.tail[:count]
            self.tail = self.tail[count:]
            offset += count

    def stop(self):
        super().stop()
        self.active.set()
        for stream in self.streams:
            with suppress(Exception):
                stream.abort()
            with suppress(Exception):
                stream.close()
        self.streams.clear()
        self.incoming.clear()
        self.outgoing.clear()
        self.tail = b""


def _grab():
    from mss import MSS

    # Create, capture and release in the same worker thread. Never use monitor
    # zero, which spans every display on a multi-monitor desktop.
    with MSS() as desktop:
        shot = desktop.grab(desktop.primary_monitor)
        frame = av.VideoFrame(shot.width, shot.height, "bgra")
        plane = frame.planes[0]
        stride = shot.width * 4
        if plane.line_size == stride:
            plane.update(shot.raw)
        else:
            src, dst = memoryview(shot.raw), memoryview(plane)
            for y in range(shot.height):
                at = y * plane.line_size
                dst[at : at + stride] = src[y * stride : (y + 1) * stride]
    scale = min(1, 1280 / frame.width, 720 / frame.height)
    return frame.reformat(
        int(frame.width * scale) & ~1, int(frame.height * scale) & ~1, "yuv420p"
    )


class _Display(VideoStreamTrack):
    def __init__(self, fail, active):
        super().__init__()
        self.fail = fail
        self.active = active
        self.start_time = time.monotonic()
        self.next_capture = self.start_time

    async def recv(self):
        await self.active.wait()
        await asyncio.sleep(max(0, self.next_capture - time.monotonic()))
        if self.readyState != "live":
            raise MediaStreamError
        now = time.monotonic()
        self.next_capture = now + 0.25
        try:
            frame = await asyncio.to_thread(_grab)
        except Exception:  # noqa: BLE001 - platform-specific capture failures must end sharing
            if self.readyState == "live":
                self.fail(
                    "Primary display capture failed. Check screen permissions or use X11 on Linux."
                )
            raise MediaStreamError from None
        if self.readyState != "live":
            raise MediaStreamError
        frame.pts = int((now - self.start_time) * 90_000)
        frame.time_base = Fraction(1, 90_000)
        return frame


async def _answer(key: str, session: dict, sdp: str) -> str:
    payload = {"session": session, "transport": {"type": "webrtc", "sdp": sdp}}
    try:
        async with (
            aiohttp.ClientSession(timeout=aiohttp.ClientTimeout(total=25)) as client,
            client.post(
                _ENDPOINT,
                json=payload,
                headers={"Authorization": f"Bearer {key}"},
                allow_redirects=False,
            ) as response,
        ):
            if response.status not in (200, 201):
                raise RuntimeError(
                    f"GPT-Live rejected the session (HTTP {response.status})."
                )
            body = bytearray()
            async for chunk in response.content.iter_chunked(16_384):
                if len(body) + len(chunk) > 256 * 1024:
                    raise ValueError
                body.extend(chunk)
            answer = json.loads(body)["transport"]["sdp"]
            if not isinstance(answer, str) or not answer:
                raise ValueError
            return answer
    except (aiohttp.ClientError, TimeoutError, ValueError, TypeError, KeyError):
        raise RuntimeError(
            "Could not establish a GPT-Live session. Check your connection."
        ) from None


class LiveMedia:
    def __init__(
        self, on_event: Callable[[dict], None], on_failure: Callable[[str], None]
    ):
        self.on_event = on_event
        self.on_failure = on_failure
        self.pc = None
        self.channel = None
        self.message_limit = _DEFAULT_LIMIT
        self.voice = _Voice(self._fail)
        self.display = None
        self.listener = None
        self.failed = False
        self.started = asyncio.Event()

    def _fail(self, message):
        if self.pc is not None and not self.failed:
            self.failed = True
            self.stop_capture()
            self.started.set()
            # Session.run owns final close. Local capture failures may still
            # have a usable data channel for session.close and final usage.
            self.on_failure(message)

    def _message(self, raw):
        if not self.pc:
            return
        try:
            event = json.loads(raw)
        except (ValueError, TypeError):
            return
        if isinstance(event, dict) and isinstance(event.get("type"), str):
            if self.failed and event["type"] != "session.closed":
                return
            if event["type"] == "session.started":
                try:
                    self.voice.activate()
                except Exception:  # noqa: BLE001 - PortAudio is optional until connection
                    self._fail("Failed to start the microphone or speakers.")
                    return
                self.started.set()
            self.on_event(event)

    async def connect(self, key: str, session: dict, screen: bool):
        if self.pc or self.voice.readyState != "live":
            raise RuntimeError("Create a new LiveMedia for each connection.")
        # No third-party STUN service. The server supplies public candidates.
        pc = self.pc = RTCPeerConnection(RTCConfiguration(iceServers=[]))
        try:
            self.voice.open()
            pc.addTrack(self.voice)
            video = None
            if screen:
                self.display = _Display(self._fail, self.voice.active)
                video = pc.addTransceiver(self.display, direction="sendonly")
                codecs = RTCRtpSender.getCapabilities("video").codecs
                h264 = [
                    codec for codec in codecs if codec.mimeType.lower() == "video/h264"
                ]
                if not h264:
                    raise RuntimeError(
                        "H.264 is unavailable. Reconnect without screen sharing."
                    )
                video.setCodecPreferences(h264)

            self.channel = pc.createDataChannel("oai-events")
            self.channel.on("message", self._message)
            self.channel.on("close", lambda: self._fail("GPT-Live disconnected."))

            @pc.on("track")
            def track_received(track):
                if track.kind == "audio" and self.listener is None:
                    self.listener = asyncio.create_task(self.voice.listen(track))

            @pc.on("connectionstatechange")
            def state_changed():
                if pc.connectionState in ("failed", "closed"):
                    self._fail("GPT-Live connection lost.")

            await pc.setLocalDescription(await pc.createOffer())
            if self.pc is not pc:
                return
            sdp = await _answer(key, session, pc.localDescription.sdp)
            del key
            if self.pc is not pc:
                return
            self.message_limit = _message_limit(sdp)
            await pc.setRemoteDescription(RTCSessionDescription(sdp=sdp, type="answer"))
            if video and video.currentDirection != "sendonly":
                raise RuntimeError(
                    "GPT-Live did not accept screen video. Reconnect without sharing."
                )
            await asyncio.wait_for(self.started.wait(), timeout=25)
        except asyncio.CancelledError:
            await self.close()
            raise
        except Exception as error:
            await self.close()
            if isinstance(error, RuntimeError):
                raise
            raise RuntimeError(
                "Could not start GPT-Live media. Check the network and retry."
            ) from None

    def send(self, event: dict):
        if (
            not self.channel
            or self.channel.readyState != "open"
            or (self.failed and event.get("type") != "session.close")
        ):
            raise RuntimeError("GPT-Live is disconnected.")
        payload = encode_event(event)
        if len(payload) > self.message_limit:
            raise RuntimeError("Event exceeds the negotiated data channel limit.")
        self.channel.send(payload)

    def set_muted(self, value: bool):
        self.voice.mute(value)

    def stop_capture(self):
        """End hardware access immediately, preserving the usage event channel."""
        if self.display:
            self.display.stop()
        self.voice.stop()
        if self.listener:
            self.listener.cancel()

    async def close(self):
        pc, self.pc = self.pc, None
        self.started.set()
        self.channel = None
        self.stop_capture()
        if self.listener:
            await asyncio.gather(self.listener, return_exceptions=True)
            self.listener = None
        if pc:
            await pc.close()
