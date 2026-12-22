// Only generated audio and a canvas video track. No desktop or mic access.
const { spawn, execFileSync } = require("node:child_process"),
  fs = require("node:fs"),
  path = require("node:path");
const profile = fs.mkdtempSync(path.resolve("profile-"));
const chrome = spawn(
  "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
  [
    "--headless=new",
    "--no-first-run",
    "--disable-background-timer-throttling",
    "--disable-sync",
    "--disable-background-networking",
    "--disable-extensions",
    "--mute-audio",
    "--autoplay-policy=no-user-gesture-required",
    "--remote-debugging-pipe",
    "--user-data-dir=" + profile,
    "about:blank",
  ],
  { stdio: ["ignore", "ignore", "ignore", "pipe", "pipe"] },
);
chrome.on("exit", () => {
  fs.rmSync(profile, { recursive: true, force: true });
  process.exit();
});
let seq = 0,
  queue = new Map(),
  sessionId,
  buffer = "";
function rpc(method, params = {}) {
  return new Promise((ok, fail) => {
    const id = ++seq;
    queue.set(id, { ok, fail });
    chrome.stdio[3].write(
      JSON.stringify({ id, sessionId, method, params }) + "\0",
    );
  });
}
chrome.stdio[4].setEncoding("utf8").on("data", (s) => {
  buffer += s;
  while (buffer.includes("\0")) {
    let i = buffer.indexOf("\0");
    let obj = JSON.parse(buffer.slice(0, i));
    buffer = buffer.slice(i + 1);
    let p = queue.get(obj.id);
    if (p) {
      queue.delete(obj.id);
      if (obj.error) p.fail(Error(obj.error.code));
      else p.ok(obj.result);
    }
  }
});
async function page(expression) {
  let r = await rpc("Runtime.evaluate", {
    expression,
    awaitPromise: true,
    returnByValue: true,
  });
  if (r.exceptionDetails)
    throw Error(
      "page " + r.exceptionDetails.text + " " + r.exceptionDetails.lineNumber,
    );
  return r.result.value;
}
async function offer(wav) {
  const ctx = (window.ctx = new AudioContext()),
    audio = ctx.createMediaStreamDestination(),
    s = (window.s = ctx.createBufferSource());
  s.buffer = await ctx.decodeAudioData(
    Uint8Array.from(atob(wav), (x) => x.charCodeAt(0)).buffer,
  );
  s.connect(audio);
  const c = document.createElement("canvas");
  c.width = 800;
  c.height = 500;
  const g = c.getContext("2d");
  const draw = () => {
    g.fillStyle = "#ddf7ff";
    g.fillRect(0, 0, 800, 500);
    g.fillStyle = "#122030";
    g.font = "44px Arial";
    g.fillText("Playback", 300, 95);
    g.fillStyle = "#00864b";
    g.fillRect(510, 290, 210, 90);
    g.fillStyle = "white";
    g.fillText("Pause", 550, 350);
    g.fillRect(10, 480, Math.floor(performance.now() / 100) % 80, 5);
  };
  draw();
  setInterval(draw, 125);
  const pc = (window.pc = new RTCPeerConnection()),
    ch = (window.ch = pc.createDataChannel("oai-events"));
  window.log = [];
  window.zero = performance.now();
  window.note = (what, obj = {}) =>
    log.push({ t: Math.round(performance.now() - zero), what, ...obj });
  pc.addTrack(audio.stream.getAudioTracks()[0], audio.stream);
  let stream = c.captureStream(8);
  pc.addTrack(stream.getVideoTracks()[0], stream);
  ch.onmessage = async (e) => {
    const ev = JSON.parse(
      typeof e.data == "string" ? e.data : await e.data.text(),
    );
    const kind = ev.type;
    if (kind == "session.started") {
      note(kind, { level: ev.session?.speech_eagerness });
      await ctx.resume();
      note("playing in 600 ms", { length: s.buffer.duration });
      s.onended = () => note("speech ended");
      s.start(ctx.currentTime + 0.6);
    }
    if (kind == "session.input_transcript.delta") note(kind);
    if (kind == "session.output_transcript.delta") note("reply");
    if (kind == "session.delegation.created") note("delegated");
    if (kind == "decision.event") note("decision");
    if (kind == "error") note("error", { code: ev.error?.code });
    if (kind == "response.event") {
      const inner = ev.event;
      if (inner.type == "response.output_item.added")
        note("added", { item: inner.item?.type });
      if (
        inner.type == "response.function_call_arguments.delta" &&
        !window.got
      ) {
        window.got = true;
        note("args");
      }
      if (inner.type == "response.completed")
        note("completion", { tier: inner.response?.service_tier });
      if (
        ["response.created", "response.completed", "response.failed"].includes(
          inner.type,
        )
      )
        note(inner.type);
      if (
        inner.type == "response.output_item.done" &&
        inner.item?.type == "function_call"
      )
        note("tool", { event: ev });
    }
  };
  await pc.setLocalDescription(await pc.createOffer());
  for (let i = 0; i < 60 && pc.iceGatheringState != "complete"; i++)
    await new Promise((r) => setTimeout(r, 80));
  return pc.localDescription.sdp;
}
async function collect() {
  const end = performance.now() + 18000;
  while (performance.now() < end) {
    if (log.some(e => ["error", "response.failed", "response.completed"].includes(e.what))) break;
    await new Promise(resolve => setTimeout(resolve, 50));
  }
  if (ch.readyState === "open") ch.send(JSON.stringify({ type: "session.close" }));
  await new Promise(resolve => setTimeout(resolve, 300));
  pc.close();
  return log;
}
async function run() {
  const target = await rpc("Target.createTarget", { url: "about:blank" });
  sessionId = (await rpc("Target.attachToTarget", { ...target, flatten: true }))
    .sessionId;
  const clip = path.join(profile, "speech.wav");
  execFileSync("/usr/bin/say", ["-v", "Samantha", "-o", clip,
    "--file-format=WAVE", "--data-format=LEI16@24000", process.argv[2]]);
  const wav = fs.readFileSync(clip, "base64");
  const sdp = await page("(" + offer + ")(" + JSON.stringify(wav) + ")");
  if (!sdp.includes("H264/90000")) throw Error("No H264");
  console.log(JSON.stringify({ sdp }));
  const answers = require("node:readline").createInterface({
    input: process.stdin,
  });
  for await (const line of answers) {
    const ans = JSON.parse(line);
    await page("pc.setRemoteDescription(" + JSON.stringify(ans) + ")");
    const events = await page(
      "(" + collect + ")()",
    );
    console.log(JSON.stringify({ events }));
    break;
  }
}
setTimeout(() => chrome.kill(), 32000);
run()
  .catch((e) =>
    console.log(JSON.stringify({ failure: e.message.slice(0, 60) })),
  )
  .finally(() => chrome.kill());
