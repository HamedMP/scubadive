import { test } from "node:test";
import assert from "node:assert/strict";
import { createReceiver } from "../web/receiver.js";

const invite = "a".repeat(64);
const code = "012345";
const packet = () => new Uint8Array(3840);

// No devices or browser APIs. Keep a clock for both the wall-time checks and
// the timers so tests can model a delayed event loop separately from timeouts.
function setup(t, restored = false) {
  t.mock.timers.enable({ apis: ["Date", "setTimeout"], now: 1_000_000 });
  const confirm = { hidden: true };
  const digits = { value: "", focus() {} };
  const share = { hidden: true };
  const resumeAudio = { hidden: true };
  const elements = { confirm, digits, share, sharing: {}, resumeAudio };
  const screen = [];
  const playing = new Set();
  const audio = {
    state: "suspended",
    currentTime: 0,
    async resume() { this.state = "running"; this.onstatechange(); },
    async close() { this.state = "closed"; this.onstatechange(); },
    createBuffer(channels, length, rate) {
      const samples = new Float32Array(length);
      return { samples, channels, rate, duration: length / rate, getChannelData: () => samples };
    },
    createBufferSource() {
      return {
        connect() {}, disconnect() {},
        start() { playing.add(this.buffer); },
        stop() { playing.delete(this.buffer); },
      };
    },
  };
  const track = { readyState: "live", stop() { this.readyState = "ended"; } };
  const stream = { getTracks: () => [track], getVideoTracks: () => [track] };
  const devices = { getDisplayMedia: async () => stream };
  const video = { readyState: 2, videoWidth: 1600, videoHeight: 900, async play() {} };
  const canvas = {
    getContext: () => ({ drawImage() {} }),
    toBlob(done) { this.finish = done; },
  };
  const globals = {
    window: new EventTarget(),
    document: {
      getElementById: name => elements[name],
      createElement: name => ({ canvas, video })[name],
    },
    navigator: { mediaDevices: devices },
    AudioContext: class { constructor() { return audio; } },
  };
  for (const [name, value] of Object.entries(globals)) {
    const original = Object.getOwnPropertyDescriptor(globalThis, name);
    Object.defineProperty(globalThis, name, { value, configurable: true });
    t.after(() => {
      if (original) Object.defineProperty(globalThis, name, original);
      else delete globalThis[name];
    });
  }
  const receive = createReceiver(invite, enabled => screen.push(enabled), restored);
  const post = (path, { key = invite, turn = 1, seq = 1, body } = {}) => receive(path, {
    method: "POST",
    headers: { Authorization: "Bearer " + key, "X-Code": code, "X-Turn": turn, "X-Seq": seq },
    body,
  });
  const status = async (path, options) => (await post(path, options)).status;
  function submit(value = code) {
    digits.value = value;
    return confirm.onsubmit({ preventDefault() {} });
  }
  return { receive, post, status, submit, confirm, digits, share, resumeAudio, playing,
    audio, devices, stream, track, screen, canvas, video };
}

test("only an authenticated invite prompts, and an incorrect answer consumes it", async t => {
  const { status, confirm, digits, submit } = setup(t);
  assert.equal(await status("/pair", { key: "wrong" }), 401);
  assert.ok(confirm.hidden);
  const pair = status("/pair");
  assert.equal(confirm.hidden, false);
  assert.equal(await status("/pair"), 401);
  await submit("654321");
  assert.equal(await pair, 403);
  assert.ok(confirm.hidden);
  assert.equal(digits.value, "");
  assert.equal(await status("/pair"), 401);
});

test("approval times out even if audio unlock is still pending", async t => {
  const { audio, status, submit, share, confirm } = setup(t);
  const unlock = Promise.withResolvers();
  audio.resume = () => unlock.promise;
  const pair = status("/pair");
  const submitting = submit();
  t.mock.timers.tick(60_000);
  assert.equal(await pair, 403);
  unlock.resolve();
  await submitting;
  assert.ok(confirm.hidden && share.hidden);
  assert.equal(audio.state, "closed");
  assert.equal(await status("/ping"), 401);
});

test("unclaimed invitation expires before the approval form can open", async t => {
  const { status, confirm } = setup(t);
  t.mock.timers.tick(120_000);
  assert.equal(await status("/pair"), 401);
  assert.ok(confirm.hidden);
});

test("approval rotates credentials, ending the page revokes audio and the session", async t => {
  const { post, submit, status, audio, playing } = setup(t);
  const pair = post("/pair");
  await submit();
  const { key, screen, canShare } = await (await pair).json();
  assert.match(key, /^[a-f0-9]{64}$/);
  assert.notEqual(key, invite);
  assert.equal(screen, false);
  assert.equal(canShare, true);
  assert.equal(await status("/start"), 401);
  assert.equal(await status("/start", { key }), 204);
  assert.equal(await status("/audio", { key, body: packet() }), 204);
  assert.equal(playing.size, 1);
  window.dispatchEvent(new Event("pagehide"));
  assert.equal(playing.size, 0);
  assert.equal(audio.state, "closed");
  assert.equal(await status("/ping", { key }), 401);
});

test("restored sessions need a local unlock and fresh turns after mute or disconnect", async t => {
  const { status, receive, resumeAudio, playing } = setup(t, true);
  assert.equal(await status("/pair"), 401);
  assert.equal(await status("/start"), 423);
  await resumeAudio.onclick();
  assert.equal(await status("/start"), 409);
  assert.equal(await status("/start", { turn: 2 }), 204);
  const body = packet();
  body.set([0, 128, 0, 64]);
  assert.equal(await status("/audio", { turn: 2, body, seq: 3 }), 204);
  assert.equal(await status("/audio", { turn: 2, body, seq: 2 }), 202);
  assert.equal(await status("/audio", { turn: 2, body, seq: 3 }), 202);
  assert.equal(await status("/audio", { turn: 2, body: body.subarray(2), seq: 4 }), 400);
  assert.equal(await status("/mute", { turn: 1 }), 204);
  assert.equal(playing.size, 1);
  const [buffer] = playing;
  assert.deepEqual([buffer.channels, buffer.rate, buffer.duration], [1, 24000, 0.08]);
  assert.deepEqual([...buffer.samples.slice(0, 2)], [-1, 0.5]);
  receive.disconnect();
  assert.equal(playing.size, 0);
  assert.equal(await status("/ping"), 204);
  assert.equal(await status("/audio", { turn: 2, body, seq: 5 }), 409);
  assert.equal(await status("/start", { turn: 3 }), 204);
  assert.equal(await status("/mute", { turn: 3 }), 204);
  assert.equal(await status("/audio", { turn: 3, body }), 409);
  assert.equal(await status("/end"), 204);
  assert.equal(await status("/ping"), 401);
});

test("bursts stay bounded and packets cannot restart a stalled turn", async t => {
  const { status, resumeAudio, playing } = setup(t, true);
  await resumeAudio.onclick();
  assert.equal(await status("/start"), 204);
  const body = packet();
  for (let seq = 1; seq <= 20; seq++) {
    assert.equal(await status("/audio", { body, seq }), 204);
    assert.ok(playing.size >= 1 && playing.size <= 4);
  }
  t.mock.timers.tick(1500);
  assert.equal(playing.size, 0);
  assert.equal(await status("/audio", { body, seq: 21 }), 409);
  assert.equal(await status("/start", { turn: 2 }), 204);
  // Wall clock advanced, but the timer callback has yet to run.
  t.mock.timers.setTime(Date.now() + 1600);
  assert.equal(await status("/audio", { turn: 2, body }), 409);
});

test("disconnect while the picker is open stops late tracks without sharing", async t => {
  const { status, receive, share, screen, devices, stream, track } = setup(t, true);
  const picker = Promise.withResolvers();
  let options;
  devices.getDisplayMedia = input => { options = input; return picker.promise; };
  assert.ok(share.hidden);
  assert.equal(await status("/ping", { key: "wrong" }), 401);
  assert.ok(share.hidden);
  await status("/ping");
  const selecting = share.onclick();
  assert.equal(options.audio, false);
  receive.disconnect();
  picker.resolve(stream);
  await selecting;
  assert.equal(track.readyState, "ended");
  assert.ok(share.hidden);
  assert.deepEqual(screen, []);
  assert.equal(await status("/frame"), 403);
});

test("revoking a share drops in-flight JPEGs and invalidates the track", async t => {
  const { status, share, screen, track, canvas, video } = setup(t, true);
  await status("/ping");
  await share.onclick();
  assert.deepEqual(screen, [true]);
  video.readyState = 1;
  assert.equal(await status("/frame"), 503);
  video.readyState = 2;
  const frame = status("/frame");
  assert.deepEqual([canvas.width, canvas.height], [1280, 720]);
  assert.equal(await status("/frame"), 429);
  await share.onclick();
  canvas.finish(new Blob(["discard"], { type: "image/jpeg" }));
  assert.equal(await frame, 403);
  assert.equal(track.readyState, "ended");
  assert.equal(video.srcObject, null);
  assert.equal(canvas.width, 0);
  assert.deepEqual(screen, [true, false]);
});

test("explicit disconnect stops audio and sharing without revoking the approved key", async t => {
  const {status, resumeAudio, share, track, playing} = setup(t, true);
  await resumeAudio.onclick();
  assert.equal(await status("/ping"), 204);
  await share.onclick();
  assert.equal(await status("/start", {turn: 3}), 204);
  assert.equal(await status("/audio", {turn: 3, body: packet()}), 204);
  assert.equal(await status("/disconnect", {key: "x", turn: 3}), 401);
  assert.equal(await status("/disconnect", {turn: 2}), 409);
  assert.equal(track.readyState, "live");
  assert.equal(playing.size, 1);
  assert.equal(await status("/disconnect", {turn: 3}), 204);
  assert.equal(track.readyState, "ended");
  assert.equal(playing.size, 0);
  assert.equal(await status("/audio", {turn: 3, body: packet()}), 409);
  assert.equal(await status("/ping"), 204);
  assert.equal(await status("/start", {turn: 4}), 204);
});
