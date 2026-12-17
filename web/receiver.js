// The standalone browser receives audio on its normal output device.
// Only the desktop Share screen button can open the system capture picker.
const reply = status => new Response(null, { status });
const keygen = () => Array.from(crypto.getRandomValues(new Uint8Array(32)),
  byte => byte.toString(16).padStart(2, "0")).join("");

export function createReceiver(secret, notifyScreen, restored = false) {
  const form = document.getElementById("confirm");
  const input = document.getElementById("digits");
  const sources = new Set();
  let ctx, key, approval, gapTimer;
  const deadline = Date.now() + 120000;
  let turn = 0, seq = 0, next = 0, last = 0;
  let ended = false;
  const share = document.getElementById("share");
  const sharing = document.getElementById("sharing");
  const resumeAudio = document.getElementById("resumeAudio");
  const canvas = document.createElement("canvas");
  let video, generation = 0, encoding = false, lastFrame = -Infinity;

  function stopSharing() {
    generation++;
    const previous = video;
    video = undefined;
    previous?.srcObject.getTracks().forEach(track => track.stop());
    if (previous) previous.srcObject = null;
    canvas.width = 0;
    share.disabled = false;
    share.textContent = "Share screen";
    sharing.hidden = true;
    if (previous) notifyScreen(false);
  }

  function enableSharing() {
    if (!navigator.mediaDevices?.getDisplayMedia || ended) return;
    share.hidden = false;
    share.onclick = async () => {
      if (video) return stopSharing();
      const current = ++generation;
      share.disabled = true;
      sharing.hidden = true;
      try {
        const stream = await navigator.mediaDevices.getDisplayMedia({
          video: { frameRate: { ideal: 6, max: 10 } }, audio: false,
        });
        if (current !== generation || ended) {
          stream.getTracks().forEach(track => track.stop());
          return;
        }
        video = document.createElement("video");
        video.muted = video.playsInline = true;
        video.srcObject = stream;
        const track = stream.getVideoTracks()[0];
        track.onended = () => { if (current === generation) stopSharing(); };
        await video.play();
        if (current !== generation) return;
        if (track.readyState !== "live") return stopSharing();
        share.textContent = "Stop sharing";
        sharing.textContent = "Sharing with your phone. Tap View screen on your phone.";
        sharing.hidden = false;
        notifyScreen(true);
      } catch (error) {
        if (current !== generation) return;
        stopSharing();
        sharing.textContent = error.name === "NotAllowedError"
          ? "Screen sharing is off. You can try again."
          : "Couldn’t share. Check your browser’s screen recording permission.";
        sharing.hidden = false;
      } finally {
        if (current === generation) share.disabled = false;
      }
    };
  }

  // Encode only on authenticated demand, at most one frame at a time.
  async function frame() {
    const source = video;
    if (!source || share.disabled) return reply(403);
    if (source.readyState < 2) return reply(503);
    if (encoding || performance.now() - lastFrame < 100) return reply(429);
    encoding = true;
    lastFrame = performance.now();
    try {
      const scale = Math.min(1, 1280 / Math.max(source.videoWidth, source.videoHeight));
      const width = Math.round(source.videoWidth * scale);
      const height = Math.round(source.videoHeight * scale);
      if (canvas.width !== width) canvas.width = width;
      if (canvas.height !== height) canvas.height = height;
      canvas.getContext("2d").drawImage(source, 0, 0, canvas.width, canvas.height);
      const blob = await new Promise(resolve => canvas.toBlob(resolve, "image/jpeg", 0.72));
      if (source !== video || ended) return reply(403);
      if (!blob) return reply(503);
      return new Response(blob);
    } finally {
      encoding = false;
    }
  }

  function disconnect() {
    stopSharing();
    share.hidden = true;
    share.onclick = null;
  }

  function flush() {
    for (const source of sources) {
      source.stop();
      source.disconnect();
    }
    sources.clear();
    next = 0;
  }

  function mute() {
    clearTimeout(gapTimer);
    last = 0;
    flush();
  }

  function end() {
    ended = true;
    if (key) {
      disconnect();
      resumeAudio.hidden = true;
      resumeAudio.onclick = null;
    }
    secret = key = undefined;
    approval?.(false);

    mute();
    ctx?.close().catch(() => {});
    window.removeEventListener("pagehide", end);
  }
  window.addEventListener("pagehide", end);

  function watch() {
    last = Date.now();
    clearTimeout(gapTimer);
    gapTimer = setTimeout(mute, 1500);
  }

  async function unlockAudio() {
    if (ended) return;
    ctx ??= new AudioContext({ latencyHint: "interactive" });
    ctx.onstatechange = () => {
      resumeAudio.hidden = ended || !key || ctx.state === "running";
      if (ctx.state !== "running") mute();
    };
    resumeAudio.onclick = () => unlockAudio().catch(() => {});
    await ctx.resume();
  }

  function confirm(code) {
    return new Promise(resolve => {
      const expires = Date.now() + 60000;
      const timer = setTimeout(() => approval(false), 60000);
      approval = ok => {
        clearTimeout(timer);
        approval = undefined;
        form.onsubmit = null;
        input.value = "";
        form.hidden = true;
        resolve(ok);
      };
      form.onsubmit = async event => {
        event.preventDefault();
        if (ctx) return;
        if (input.value.trim() !== code || Date.now() >= expires) return approval(false);
        try {
          // Browser audio must be unlocked within this desktop gesture.
          await unlockAudio();
          approval?.(ctx.state === "running" && Date.now() < expires);
        } catch {
          approval?.(false);
        }
      };
      input.value = "";
      form.hidden = false;
      input.focus();
    });
  }

  function play(bytes) {
    const pcm = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
    const buffer = ctx.createBuffer(1, 1920, 24000);
    const samples = buffer.getChannelData(0);
    for (let i = 0; i < samples.length; i++) samples[i] = pcm.getInt16(i * 2, true) / 32768;

    const now = ctx.currentTime;
    // Drop the backlog on a network burst. Keep at most four 80 ms packets.
    if (next - now > 0.24 || sources.size >= 4) flush();
    if (next <= now) next = now + 0.04;
    const source = ctx.createBufferSource();
    source.buffer = buffer;
    source.connect(ctx.destination);
    source.onended = () => sources.delete(source);
    source.start(next);
    sources.add(source);
    next += buffer.duration;
  }

  async function receive(path, options) {
    if (ended || (!key && Date.now() >= deadline)) {
      if (!ended) end();
      return reply(401);
    }
    if (options.method !== "POST") return reply(405);
    const headers = new Headers(options.headers);
    const auth = headers.get("Authorization");
    if (path === "/pair") {
      if (!secret || auth !== "Bearer " + secret) return reply(401);
      secret = undefined; // Only the first authenticated attempt can prompt.
      const code = headers.get("X-Code");
      if (!/^\d{6}$/.test(code) || !await confirm(code) || ended) {
        end();
        return reply(403);
      }
      key = keygen();
      enableSharing();
      return Response.json({ key, screen: false, canShare: !share.hidden });
    }
    if (!key || auth !== "Bearer " + key) return reply(401);
    if (path === "/end") {
      end();
      return reply(204);
    }
    if (last && Date.now() - last >= 1500) mute();
    if (path === "/ping") {
      if (share.hidden) enableSharing();
      if (ctx && ctx.state !== "running") ctx.resume().catch(() => {});
      return reply(204);
    }
    if (path === "/frame") return frame();
    const id = Number(headers.get("X-Turn"));
    if (!Number.isSafeInteger(id) || id < 1) return reply(400);
    if (path === "/disconnect") {
      if (id < turn) return reply(409);
      turn = id;
      mute();
      disconnect();
      return reply(204);
    }
    if (path === "/mute") {
      if (id >= turn) {
        turn = id;
        mute();
      }
      return reply(204);
    }
    if (path === "/start") {
      if (id <= turn) return reply(409);
      turn = id;
      mute();
      if (ctx?.state !== "running") {
        resumeAudio.hidden = false;
        return reply(423);
      }
      seq = 0;
      watch();
      return reply(204);
    }
    if (path !== "/audio") return reply(404);
    const n = Number(headers.get("X-Seq"));
    const bytes = options.body;
    if (!Number.isSafeInteger(n) || n < 1 || !(bytes instanceof Uint8Array) || bytes.byteLength !== 3840) {
      return reply(400);
    }
    if (turn !== id || !last || ctx.state !== "running") return reply(409);
    if (n <= seq) return reply(202);
    seq = n;
    try {
      play(bytes);
    } catch {
      mute();
      return reply(503);
    }
    watch();
    return reply(204);
  }
  if (restored) {
    key = secret;
    secret = undefined;
    resumeAudio.hidden = false;
    resumeAudio.onclick = () => unlockAudio().catch(() => {});
    // The first authenticated ping exposes Share screen. Before then there
    // is no peer to receive the grant or release a capture on disconnect.
  }
  receive.end = end;
  receive.disconnect = () => {
    mute();
    disconnect();
  };
  return receive;
}
