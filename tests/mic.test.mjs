import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { runInNewContext } from "node:vm";
import { createMic, setKey } from "../web/mic.js";

const source = readFileSync(new URL("../web/worklet.js", import.meta.url), "utf8");

for (const rate of [24000, 44100, 48000]) {
  test(`one second at ${rate}Hz produces 12 full frames plus 40ms`, () => {
    const frames = [];
    let processor;
    runInNewContext(source, {
      sampleRate: rate,
      currentTime: 0,
      AudioWorkletProcessor: class {
        port = { postMessage: value => frames.push(value) };
      },
      registerProcessor(name, Processor) {
        assert.equal(name, "phone-mic");
        processor = new Processor();
      },
    });
    const input = new Float32Array(rate * 2).fill(-0.5);
    input.fill(1.2, rate);
    for (let i = 0; i < input.length; i += 128) {
      processor.process([[input.subarray(i, i + 128)]]);
      if (i < rate && i + 128 >= rate) assert.equal(frames.length, 12);
    }
    assert.equal(frames.length, 25);
    for (const [index, frame] of frames.entries()) {
      assert.equal(frame.pcm.byteLength, 3840);
      assert.equal(frame.peak, index < 12 ? 0.5 : 1);
      const data = new DataView(frame.pcm);
      for (let i = 0; i < 1920; i++) {
        assert.equal(data.getInt16(i * 2, true), index * 1920 + i < 24000 ? -16384 : 32767);
      }
    }
  });
}

function setup(t, { autoStart = true } = {}) {
  const calls = [], starts = [], errors = [], levels = [], tracks = [];
  function media() {
    const track = { readyState: "live", stop() { this.readyState = "ended"; } };
    tracks.push(track);
    return { getTracks: () => [track], getAudioTracks: () => [track] };
  }
  let node;
  class MockNode {
    port = { close() {} };
    connect(target) { return target; }
    disconnect() {}
  }
  const mocks = {
    AudioContext: class {
      currentTime = 0;
      audioWorklet = { addModule: async () => {} };
      async resume() {}
      async close() {}
      createMediaStreamSource() { return new MockNode(); }
    },
    AudioWorkletNode: class extends MockNode {
      constructor() { super(); node = this; }
    },
    navigator: { mediaDevices: { getUserMedia: async () => media() } },
    fetch(path, options) {
      const { promise, resolve } = Promise.withResolvers();
      const request = { path, ...options, reply: (status = 204) => resolve({ status }) };
      if (path === "/start") {
        starts.push(request);
        if (autoStart) request.reply();
      } else calls.push(request);
      return promise;
    },
  };
  for (const [name, value] of Object.entries(mocks)) {
    const original = Object.getOwnPropertyDescriptor(globalThis, name);
    Object.defineProperty(globalThis, name, { value, configurable: true });
    t.after(() => {
      if (original) Object.defineProperty(globalThis, name, original);
      else delete globalThis[name];
    });
  }
  setKey("test");
  const mic = createMic({ onLevel: n => levels.push(n), onError: e => errors.push(e) });
  function emit(value, time = 0) {
    node.port.onmessage({ data: { pcm: new Uint8Array(3840).fill(value), time, peak: 0.75 } });
  }
  return { mic, calls, starts, tracks, errors, levels, emit, media, connected: () => !!node };
}

test("three overlapping uploads, latest waiting frame only, mute rejects late callbacks", async t => {
  const { mic, calls, starts, emit, tracks, levels, errors } = setup(t);
  await mic.start();
  assert.equal(starts[0].method, "POST");
  assert.deepEqual(starts[0].headers, { Authorization: "Bearer test", "X-Turn": "1" });
  emit(0, -0.5);
  emit(1);
  emit(2);
  emit(3);
  emit(4);
  emit(5);
  assert.equal(calls.length, 3);
  assert.equal(calls[0].body[0], 1);
  assert.deepEqual(calls[0].headers, { Authorization: "Bearer test", "X-Turn": "1", "X-Seq": "1" });
  calls[0].reply(202);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(calls[3].body[0], 5);
  assert.equal(calls[1].headers["X-Seq"], "2");
  mic.stop();
  mic.stop();
  assert.equal(tracks[0].readyState, "ended");
  assert.equal(levels.at(-1), 0);
  assert.equal(calls[1].signal.aborted, true);
  assert.equal(calls[4].path, "/mute");
  assert.equal(calls[4].keepalive, true);
  await mic.start();
  calls[1].reply(409);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(errors.length, 0);
  emit(4);
  assert.equal(calls[5].headers["X-Turn"], "2");
  assert.equal(calls[5].headers["X-Seq"], "1");
  calls[5].reply(409);
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(errors.length, 1);
  assert.equal(calls[6].path, "/mute");
  assert.equal(tracks[1].readyState, "ended");
});

test("late permission never reopens a stopped microphone", async t => {
  const { mic, tracks, media, calls, starts } = setup(t);
  const grant = Promise.withResolvers();
  navigator.mediaDevices.getUserMedia = () => grant.promise;
  const starting = mic.start();
  mic.stop();
  grant.resolve(media());
  await assert.rejects(starting, { name: "AbortError" });
  assert.equal(tracks[0].readyState, "ended");
  assert.equal(starts.length, 0);
  assert.deepEqual(calls.map(c => c.path), ["/mute"]);
});

test("host rejection mutes the same turn without connecting audio", async t => {
  const { mic, calls, starts, tracks, connected } = setup(t, { autoStart: false });
  const starting = mic.start();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(connected(), false);
  starts[0].reply(409);
  await assert.rejects(starting, /couldn’t start listening/);
  assert.equal(connected(), false);
  assert.equal(tracks[0].readyState, "ended");
  assert.deepEqual(calls.map(c => c.path), ["/mute"]);
  assert.deepEqual(calls[0].headers, starts[0].headers);
});

test("Skydive already live or unavailable leaves the phone ready to retry", async t => {
  const { mic, starts, tracks, connected } = setup(t, { autoStart: false });
  for (const [status, message] of [[403, /Device Control and Data Access or Accessibility/], [422, /virtual mic/], [502, /start listening/], [412, /already listening/], [423, /Resume audio/], [424, /Open Skydive/]]) {
    const starting = mic.start();
    await new Promise(resolve => setImmediate(resolve));
    starts.at(-1).reply(status);
    await assert.rejects(starting, message);
    assert.equal(tracks.at(-1).readyState, "ended");
    assert.equal(connected(), false);
  }
  const retry = mic.start();
  await new Promise(resolve => setImmediate(resolve));
  starts.at(-1).reply();
  await retry;
  assert.ok(connected());
  mic.stop();
});

test("start timeout aborts after eight seconds and ignores a late ack", async t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { mic, calls, starts, errors, tracks, connected } = setup(t, { autoStart: false });
  const starting = mic.start();
  await new Promise(resolve => setImmediate(resolve));
  t.mock.timers.tick(7999);
  assert.equal(calls.length, 0);
  assert.equal(connected(), false);
  t.mock.timers.tick(1);
  assert.equal(starts[0].signal.aborted, true);
  assert.equal(tracks[0].readyState, "ended");
  assert.equal(errors.length, 1);
  starts[0].reply();
  await assert.rejects(starting, { name: "AbortError" });
  assert.equal(connected(), false);
  assert.deepEqual(calls.map(c => c.path), ["/mute"]);
});

test("watchdog tears down stalled upload and queued frame", async t => {
  t.mock.timers.enable({ apis: ["setTimeout"] });
  const { mic, calls, emit, tracks, errors } = setup(t);
  await mic.start();
  emit(1);
  emit(2);
  t.mock.timers.tick(1000);
  calls[0].reply();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(tracks[0].readyState, "ended");
  assert.equal(errors.length, 1);
  assert.deepEqual(calls.map(c => c.path), ["/audio", "/audio", "/mute"]);
});

test("a fresh track may start muted after unlock and recover before sending audio", async t => {
  const { mic, starts } = setup(t);
  const track = Object.assign(new EventTarget(), {
    readyState: "live", muted: true, stop() { this.readyState = "ended"; },
  });
  navigator.mediaDevices.getUserMedia = async () => ({
    getTracks: () => [track], getAudioTracks: () => [track],
  });
  const starting = mic.start();
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(starts.length, 0);
  track.muted = false;
  track.dispatchEvent(new Event("unmute"));
  await starting;
  assert.equal(starts.length, 1);
  mic.stop();
  assert.equal(track.readyState, "ended");
});

test("cancel while waiting for an interrupted input prevents later unmute", async t => {
  const { mic, starts } = setup(t);
  const track = Object.assign(new EventTarget(), {
    readyState: "live", muted: true, stop() { this.readyState = "ended"; },
  });
  navigator.mediaDevices.getUserMedia = async () => ({
    getTracks: () => [track], getAudioTracks: () => [track],
  });
  const starting = mic.start();
  await new Promise(resolve => setImmediate(resolve));
  mic.stop();
  track.dispatchEvent(new Event("unmute"));
  await assert.rejects(starting, { name: "AbortError" });
  assert.equal(starts.length, 0);
  assert.equal(track.readyState, "ended");
});
