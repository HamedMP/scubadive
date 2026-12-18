"""Offline codec loopbacks with synthetic callbacks, no devices or sockets."""

import asyncio
import json
import sys
from unittest.mock import MagicMock, Mock

import mss
import pytest
from aiortc import RTCPeerConnection
from aiortc.codecs import CODECS, depayload, get_decoder, get_encoder
from aiortc.jitterbuffer import JitterFrame
from aiortc.mediastreams import MediaStreamError

import media
from media import LiveMedia


def roundtrip(name, frame):
    codec = next(c for c in CODECS[name.split("/")[0]] if c.mimeType == name)
    packets, timestamp = get_encoder(codec).encode(frame)
    payload = b"".join(depayload(codec, p) for p in packets)
    return get_decoder(codec).decode(JitterFrame(payload, timestamp))[0]


def test_audio_capture_mute_and_playback():
    async def run():
        live = LiveMedia(pytest.fail, pytest.fail)
        mic = live.voice
        mic.rate = mic.output_rate = 48_000
        mic.channels = 2
        mic.activate()
        wave = b"\x00\x10" * 480 + b"\x00\xf0" * 480

        async def sample():
            mic.capture(wave, 960, None, None)
            return await mic.recv()

        frame = await sample()
        assert frame.pts == 0 and bytes(frame.planes[0]) == wave
        incoming = roundtrip("audio/opus", frame)
        mic.capture(wave, 960, None, None)
        live.set_muted(True)
        assert not any(bytes((await sample()).planes[0]))
        live.set_muted(False)
        assert not any(bytes((await sample()).planes[0]))
        assert bytes((await sample()).planes[0]) == wave

        track = asyncio.Queue()
        track.recv = track.get
        live.listener = asyncio.create_task(mic.listen(track))
        track.put_nowait(incoming)
        await asyncio.sleep(0)
        output = bytearray(960 * 4 + 128)
        mic.play(output, len(output) // 4, None, None)
        assert any(output) and not any(output[-128:])
        await live.close()
        with pytest.raises(MediaStreamError):
            await mic.recv()

    asyncio.run(run())


def test_primary_display_h264(monkeypatch):
    async def inline(fn):
        return fn()

    monkeypatch.setattr(asyncio, "to_thread", inline)
    context = MagicMock()
    desktop = context.__enter__.return_value
    pixels = bytearray([0, 0, 255, 255]) * (323 * 181)
    desktop.grab.return_value = mss.ScreenShot.from_size(pixels, 323, 181)
    monkeypatch.setattr(mss, "MSS", lambda: context)

    async def run():
        gate = asyncio.Event()
        display = media._Display(pytest.fail, gate)
        waiting = asyncio.create_task(display.recv())
        await asyncio.sleep(0)
        desktop.grab.assert_not_called()
        gate.set()
        frame = await waiting
        desktop.grab.assert_called_once_with(desktop.primary_monitor)
        decoded = roundtrip("video/H264", frame)
        assert decoded.width == 322 and decoded.height == 180
        assert bytes(decoded.planes[0])[0] > 60
        display.stop()

    asyncio.run(run())


@pytest.mark.parametrize("screen", [True, False])
def test_offer_and_cleanup(monkeypatch, screen):
    # Exercise real SDP generation, stopping before ICE opens any UDP sockets.
    class OfflinePeer(RTCPeerConnection):
        offer = None

        @property
        def localDescription(self):
            return self.offer

        async def setLocalDescription(self, offer):
            self.offer = offer

    sd = Mock()
    sd.query_devices.return_value = {
        "default_samplerate": 48_000,
        "max_output_channels": 2,
    }
    monkeypatch.setitem(sys.modules, "sounddevice", sd)
    monkeypatch.setattr(media, "RTCPeerConnection", OfflinePeer)
    monkeypatch.setattr(mss, "MSS", pytest.fail)
    events = []
    offers = []

    async def offline(key, session, sdp):
        offers.append(sdp)
        assert live.channel.label == "oai-events"
        sd.RawInputStream.return_value.start.assert_not_called()
        live.channel.emit("message", '{"type":"session.started"}')
        sd.RawInputStream.return_value.start.assert_called_once()
        live.stop_capture()
        assert live.channel.label == "oai-events"
        assert live.voice.readyState == "ended"
        assert not screen or live.display.readyState == "ended"
        raise RuntimeError("offline")

    monkeypatch.setattr(media, "_answer", offline)
    live = LiveMedia(events.append, pytest.fail)

    async def run():
        with pytest.raises(RuntimeError, match="offline"):
            await live.connect("", {}, screen)
        assert live.pc is None and live.voice.readyState == "ended"
        sd.RawInputStream.return_value.close.assert_called_once()
        sd.RawOutputStream.return_value.close.assert_called_once()
        await live.close()

    asyncio.run(run())
    assert events == [{"type": "session.started"}]
    offer = offers[0]
    assert "m=audio" in offer and "opus/48000" in offer and "m=application" in offer
    assert ("m=video" in offer) == screen
    if screen:
        assert "H264/90000" in offer and "VP8" not in offer and "a=sendonly" in offer


def test_event_send():
    live = LiveMedia(pytest.fail, pytest.fail)
    live.channel = Mock(readyState="open")
    event = {"type": "session.close"}
    live.send(event)
    assert json.loads(live.channel.send.call_args.args[0]) == event


@pytest.mark.parametrize("status", [200, 201, 401])
def test_bounded_session_answer(monkeypatch, status):
    async def chunks(size):
        yield b'{"transport":{"sdp":"answer"}}'
        if oversized:
            for _ in range(17):
                yield b" " * size

    client = MagicMock()
    session = client.return_value.__aenter__.return_value = MagicMock()
    response = session.post.return_value.__aenter__.return_value = MagicMock()
    response.status = status
    response.content.iter_chunked.side_effect = chunks
    monkeypatch.setattr(media.aiohttp, "ClientSession", client)

    oversized = False
    if status == 401:
        with pytest.raises(RuntimeError, match="HTTP 401"):
            asyncio.run(media._answer("", {}, "offer"))
        return
    assert asyncio.run(media._answer("", {}, "offer")) == "answer"
    assert session.post.call_args.kwargs["allow_redirects"] is False
    assert session.post.call_args.kwargs["json"]["transport"] == {
        "type": "webrtc",
        "sdp": "offer",
    }
    oversized = True
    with pytest.raises(RuntimeError):
        asyncio.run(media._answer("", {}, "offer"))


@pytest.mark.parametrize(
    "limit,expected",
    [(None, 65536), (0, 220 * 1024), (8192, 8192), (400000, 220 * 1024)],
)
def test_peer_application_message_limit(limit, expected):
    answer = (
        "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 0\r\na=max-message-size:99\r\n"
        "m=application 9 UDP/DTLS/SCTP webrtc-datachannel\r\n"
    )
    if limit is not None:
        answer += f"a=max-message-size:{limit}\r\n"
    assert media._message_limit(answer) == expected


def test_send_enforces_exact_serialized_limit():
    live = LiveMedia(pytest.fail, pytest.fail)
    live.channel = Mock(readyState="open")
    event = {"type": "example", "value": 'é"'}
    live.message_limit = len(media.encode_event(event).encode())
    live.send(event)
    live.message_limit -= 1
    with pytest.raises(RuntimeError, match="limit"):
        live.send(event)
    live.channel.send.assert_called_once()
