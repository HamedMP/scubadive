import { request } from "./transport.js";
let key;
let nextTurn = 1;

// Use a fresh turn range after reload so a previous mute cannot fence
// off the newly acquired microphone on the still-running host.
export function setKey(sessionKey, firstTurn = 1) {
  nextTurn = firstTurn;
  key = sessionKey;
}

export function commandTurn() { return nextTurn++; }

export function disconnectTurn() {
  return Math.max(Date.now(), nextTurn);
}

const stalled = "Audio stopped reaching your laptop. Tap the mic to try again.";
const unavailable = "Your laptop couldn’t start listening. Check it and tap the mic to retry.";
const interrupted = "The microphone was interrupted. Tap the mic to try again.";

function closeTracks(stream) {
  for (const track of stream.getTracks()) track.stop();
}

// After unlocking, a newly acquired input can still be initially muted.
// Wait only during an explicit start. A mute during a live turn still stops it.
function waitForInput(track, signal) {
  if (!track || track.readyState !== "live") throw new Error(interrupted);
  if (!track.muted) return;
  return new Promise((resolve, reject) => {
    function finish() {
      track.removeEventListener("unmute", finish);
      track.removeEventListener("ended", finish);
      signal.removeEventListener("abort", finish);
      if (signal.aborted || track.readyState !== "live" || track.muted) reject(new Error(interrupted));
      else resolve();
    }
    track.addEventListener("unmute", finish);
    track.addEventListener("ended", finish);
    signal.addEventListener("abort", finish);
  });
}

export function createMic({ onLevel, onError }) {
  let active;

  function stop({ ending = false } = {}) {
    const turn = active;
    if (!turn) return;
    active = null;
    clearTimeout(turn.timer);
    turn.controller.abort();
    turn.pending = null;
    if (turn.node) {
      turn.node.port.onmessage = null;
      turn.node.port.close();
      turn.node.disconnect();
    }
    turn.source?.disconnect();
    if (turn.stream) closeTracks(turn.stream);
    turn.ctx.close().catch(() => {});
    // A canceled fetch might already be at the laptop. Fence off this
    // specific turn there, even when the page is going into the background.
    // /end also mutes atomically. Avoid racing it with a second request.
    if (!ending) request("/mute", {
      method: "POST",
      redirect: "error",
      headers: turn.headers,
      keepalive: true,
    }).catch(() => {}); // The host also mutes on transport loss.
    onLevel(0);
  }

  function fail(turn, message) {
    if (turn !== active) return;
    stop();
    onError(message);
  }

  function armTimeout(turn, ms = 1000, message = stalled) {
    clearTimeout(turn.timer);
    turn.deadline = performance.now() + ms;
    turn.timer = setTimeout(() => fail(turn, message), ms);
  }

  // Allow three uploads to overlap on cellular links. Under pressure keep only the newest
  // frame, never a recording that will play back later.
  async function send(turn, frame) {
    if (performance.now() >= turn.deadline) return fail(turn, stalled);
    if (turn.ctx.currentTime - frame.time > 0.16) return;
    if (turn.sending >= 3) {
      turn.pending = frame;
      return;
    }
    turn.sending++;
    try {
      const response = await request("/audio", {
        method: "POST",
        redirect: "error",
        headers: { ...turn.headers, "X-Seq": String(++turn.seq) },
        body: frame.pcm,
        signal: turn.controller.signal,
      });
      if (active !== turn) return;
      if (performance.now() >= turn.deadline) return fail(turn, stalled);
      // A newer packet may have reached the device first. A late frame
      // does not count as a successful write for the microphone watchdog.
      if (response.status === 204) armTimeout(turn);
      else if (response.status !== 202) return fail(turn, stalled);
      turn.sending--;
      const next = turn.pending;
      turn.pending = null;
      if (next) void send(turn, next);
    } catch {
      fail(turn, stalled);
    }
  }

  async function start(test = false) {
    if (active) throw new Error("Microphone is already active.");
    if (!key) throw new Error("Pair your laptop first.");
    if (!navigator.mediaDevices?.getUserMedia || !globalThis.AudioContext) {
      throw new Error("Microphone access requires a secure browser connection.");
    }
    const turn = active = {
      // Use the current hardware rate after audio route changes. The worklet
      // converts it to the wire rate, including on 44.1 and 48 kHz devices.
      ctx: new AudioContext(),
      controller: new AbortController(),
      seq: 0,
      sending: 0,
      headers: { Authorization: "Bearer " + key, "X-Turn": String(nextTurn++) },
    };
    const { ctx } = turn;
    const canceled = () => new DOMException("Microphone stopped", "AbortError");
    try {
      if (!ctx.audioWorklet) throw new Error("This browser does not support microphone streaming.");
      // Resume within the tap and ask for permission without waiting for
      // the worklet. A permission prompt can outlive the entire turn.
      armTimeout(turn, 30000, interrupted);
      await Promise.all([
        ctx.resume(),
        ctx.audioWorklet.addModule("/worklet.js"),
        navigator.mediaDevices.getUserMedia({ audio: { channelCount: 1 } }).then(async stream => {
          if (turn !== active) {
            closeTracks(stream);
            throw canceled();
          }
          turn.stream = stream;
          // Bound capture even if the worklet download or resume hangs.
          armTimeout(turn, 5000, interrupted);
          if (ctx.state === "interrupted" || ctx.state === "suspended") await ctx.resume();
        }),
      ]);
      if (turn !== active) throw canceled();
      const track = turn.stream.getAudioTracks()[0];
      await waitForInput(track, turn.controller.signal);
      if (turn !== active) throw canceled();
      track.onended = track.onmute = () => fail(turn, interrupted);
      // Wait until the laptop is ready before connecting the microphone.
      // Never queue speech while the receiving app starts.
      armTimeout(turn, 8000, unavailable);
      const response = await request(test ? "/test-start" : "/start", {
        method: "POST",
        redirect: "error",
        headers: turn.headers,
        signal: turn.controller.signal,
      });
      if (turn !== active) throw canceled();
      if (response.status === 412) throw new Error("Skydive is already listening or connecting. Choose Mute Skydive, then tap the mic again.");
      if (response.status === 403) throw new Error("On your Mac, open the dive mask menu → Open Privacy Settings. Enable Scubadive under Device Control and Data Access or Accessibility.");
      if (response.status === 422) throw new Error("Couldn’t switch to the virtual mic. Check the Mac input in Scubadive.");
      if (response.status === 424) throw new Error("Can’t find the mic button. Open Skydive from this phone and try again.");
      if (response.status === 502) throw new Error("Skydive didn’t start listening. Check its connection and account access.");
      if (response.status === 423) throw new Error("Resume audio in the Mac menu or laptop browser, then tap the mic again.");
      if (response.status !== 204 || performance.now() >= turn.deadline) throw new Error(unavailable);
      if (track.readyState !== "live" || track.muted) throw new Error(interrupted);
      turn.source = ctx.createMediaStreamSource(turn.stream);
      turn.node = new AudioWorkletNode(ctx, "phone-mic");
      turn.node.onprocessorerror = () => fail(turn, interrupted);
      turn.node.port.onmessage = ({ data }) => {
        if (turn !== active) return;
        onLevel(data.peak);
        if (turn === active) void send(turn, data);
      };
      turn.source.connect(turn.node).connect(ctx.destination);
      armTimeout(turn);
    } catch (error) {
      if (turn !== active) throw canceled();
      stop();
      throw error;
    }
  }

  return { start, stop };
}
