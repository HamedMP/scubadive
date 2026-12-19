import {preview} from "./preview.mjs";
// Run from the Linux checkout after syncing the same sources to the Mac.
// MAC=... HERDR=/.../herdr-core SCUBA_DIR=/.../scubadive node tests/web-menu.mjs
// Add --preview after pnpm build to use the local phone bundle. Both modes
// use the real signaling service, WKWebView relay and a discard-only host.
import {spawn, execFileSync} from "node:child_process";
import {setTimeout as delay} from "node:timers/promises";
import {chromium} from "playwright-core";

const {MAC, HERDR, SCUBA_DIR, CHROMIUM} = process.env;
if (!/^[a-z0-9][a-z0-9.@_-]+$/i.test(MAC || "") ||
    ![HERDR, SCUBA_DIR].every(p => /^\/[a-z0-9._/-]+$/i.test(p || ""))) {
  throw Error("Set MAC to an SSH host and HERDR and SCUBA_DIR to absolute Mac paths.");
}

// Herdr buffers stdin and stdout until exit. A private temporary directory
// lets the Mac exchange its invitation and approval with the browser test.
const ssh = ["-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10",
  MAC, HERDR, "exec", "--timeout", "360", "-i", "/bin/bash"];
function remote(script) {
  try {
    return execFileSync("ssh", ssh, {input: "set -eu\numask 077\n"+script, encoding:"utf8", timeout:15000}).trim();
  } catch { throw Error("Mac helper command failed"); }
}
const dir = remote('mktemp -d /tmp/scuba-web.XXXXXXXX');
if (!/^\/tmp\/scuba-web\.[A-Za-z0-9]{8}$/.test(dir)) throw Error("Invalid Mac test directory");
const host = spawn("ssh", ssh, {stdio:["pipe","ignore","inherit"]});
const exit = new Promise(resolve => {
  host.once("error", () => resolve(-1));
  host.once("close", resolve);
});
host.stdin.on("error", () => {});
host.stdin.end(`set -euo pipefail
umask 077
cd ${SCUBA_DIR}
touch ${dir}/web
./mac/build.sh </dev/null >&2
swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macosx14.0" \
  mac/AudioDevices.swift ios/Scubadive/CanvasVector.swift mac/Menu/{Relay,Session,TrustedPhone,PhoneLive,LiveProtocol,LiveDirect,LiveGoogle,LiveCanvas,LiveBrowser,LiveDesktop,ScreenPrivacy,LiveWriting}.swift tests/MenuSmoke.swift -o target/release/MenuSmokeWeb </dev/null >&2
exec target/release/MenuSmokeWeb --self-test ${dir}`);
async function waitFile(name, timeout = 15000) {
  const end = Date.now() + timeout;
  while (Date.now() < end && host.exitCode === null) {
    const data = remote(`cd ${dir}; if test -s ${name}; then cat ${name}; fi`);
    if (data) return data;
    await delay(350);
  }
  throw Error("Mac helper unavailable");
}

// Observe acknowledgments from Rust, not just the optimistic phone UI.
// Do not retain request bodies, keys, verification digits or audio samples.
function instrument() {
  const ack = window.smokeReplies = [];
  const tracks = window.smokeTracks = [];
  const devices = navigator.mediaDevices;
  const get = devices.getUserMedia.bind(devices);
  devices.getUserMedia = async options => {
    if (!options.audio || options.video) throw Error("Unexpected media request");
    const stream = await get(options);
    tracks.push(...stream.getTracks());
    return stream;
  };
  devices.getDisplayMedia = async () => { throw Error("No displays in this test"); };
  const send = RTCDataChannel.prototype.send;
  const seen = new WeakMap();
  RTCDataChannel.prototype.send = function(data) {
    if (this.label === "control" && typeof data === "string") {
      let pending = seen.get(this);
      if (!pending) {
        pending = new Map();
        seen.set(this, pending);
        this.addEventListener("message", e => {
          const {id, status} = JSON.parse(e.data);
          if (!pending.has(id)) return;
          ack.push({...pending.get(id), status});
          pending.delete(id);
        });
      }
      const {id, path, turn, audio} = JSON.parse(data);
      pending.set(id, {path, turn, bytes: audio ? atob(audio).length : 0});
    }
    return send.call(this, data);
  };
}

let browser, phone;
let stage = "Mac build and QR decoding";
try {
  const invitation = await waitFile("scuba-test-invite", 240000);
  if (!/^https:\/\/scubadive\.dev\/pair#[a-f0-9]{64}$/.test(invitation)) throw Error();
  stage = "mobile browser startup";
  browser = await chromium.launch({executablePath: CHROMIUM, args: [
    "--use-fake-device-for-media-stream", "--use-fake-ui-for-media-stream",
  ]});
  phone = await browser.newPage({isMobile:true, hasTouch:true, viewport:{width:390,height:844}});
  await phone.addInitScript(instrument);
  await preview(phone);
  stage = "loading the mobile pairing page";
  await phone.goto(invitation, {waitUntil:"domcontentloaded"});
  await phone.waitForFunction(() => !location.hash && /^\d{6}$/.test(document.querySelector("#code")?.textContent));
  stage = "WebRTC signaling and native approval prompt";
  const code = await phone.locator("#code").textContent();
  if (!/^\d{6}$/.test(code)) throw Error();
  remote(`cd ${dir}; printf %s ${code} > tmp && mv tmp scuba-test-answer`);
  stage = "native confirmation";
  await waitFile("paired", 50000);
  const muted = () => phone.waitForSelector('body.online[data-state="muted"] #toggle:enabled', {timeout:35000});
  await muted();
  if (!await phone.evaluate(() => window.smokeReplies.some(r => r.path === "/pair" && r.status === 200)
      && !window.smokeTracks.length && !document.querySelector("#code").textContent)) throw Error();
  console.log("Menu QR, six-digit confirmation and muted start passed.");

  async function turn(number) {
    stage = "audio turn " + number;
    const before = await phone.evaluate(() => window.smokeReplies.length);
    await phone.tap("#toggle");
    await phone.waitForFunction(start => {
      const replies = window.smokeReplies.slice(start);
      const ready = replies.find(r => r.path === "/start" && r.status === 204);
      return document.body.dataset.state === "live" && ready &&
        replies.filter(r => r.path === "/audio" && r.turn === ready.turn &&
          r.status === 204 && r.bytes === 3840).length >= 6;
    }, before, {timeout:15000});
    stage = "mute confirmation " + number;
    await phone.tap("#toggle");
    await muted();
    await phone.waitForFunction(start => {
      const replies = window.smokeReplies.slice(start);
      const ready = replies.find(r => r.path === "/start" && r.status === 204);
      return replies.some(r => r.path === "/mute" && r.status === 204 && r.turn === ready.turn)
        && window.smokeTracks.length > 0 && window.smokeTracks.every(t => t.readyState === "ended");
    }, before, {timeout:8000});
    console.log("Synthetic microphone turn", number, "passed with host audio and mute acknowledgments.");
  }
  await turn(1);
  await turn(2);
  stage = "voice test";
  await phone.tap("#skydive");
  await phone.tap("#testVoice");
  await phone.waitForSelector('body[data-state="live"]');
  await muted();
  await waitFile("scuba-test-clip");
  console.log("Mac decoded and deleted the five-second synthetic voice test.");
  stage = "reconnect after reload";
  await phone.reload();
  await muted();
  if (!await phone.evaluate(() => !window.smokeTracks.length && !document.querySelector("#code").textContent
      && window.smokeReplies.some(r => r.path === "/ping" && r.status === 204))) throw Error();
  await turn(3);
  stage = "menu pause";
  remote(`touch ${dir}/pause`);
  await waitFile("pause-ok");
  stage = "trusted reconnect after helper restart";
  remote(`touch ${dir}/scuba-test-restart`);
  await waitFile("scuba-test-restored", 30000);
  await phone.evaluate(() => { window.smokeReplies.length = 0; });
  await phone.waitForFunction(() => window.smokeReplies.some(r => r.path === "/ping" && r.status === 204),
    null, {timeout: 45000});
  await muted();
  console.log("Trusted reconnect after host restart passed without another QR.");
  stage = "audio paused across trusted reconnect";
  await phone.tap("#toggle");
  await phone.waitForFunction(() => window.smokeReplies.some(r => r.path === "/start" && r.status === 423));
  remote(`touch ${dir}/resume`);
  await waitFile("resume-ok");
  await muted();
  await turn(4);
  stage = "Mac disconnect without automatic retry";
  remote(`touch ${dir}/disconnect`);
  await waitFile("disconnected");
  await phone.waitForSelector('body[data-state="reconnecting"]', {timeout:30000});
  await delay(2400);
  if (!await phone.evaluate(() => document.body.dataset.state === "reconnecting")) throw Error();
  remote(`touch ${dir}/reconnect`);
  await muted();
  await turn(5);
  console.log("Mac disconnect stayed offline until local reconnect. Same approval, fresh audio.");
  stage = "phone unpair and Mac shutdown";
  await phone.tap("#end");
  await phone.waitForSelector('body[data-state="offline"]');
  if (await Promise.race([exit, delay(10000, -1, {ref:false})]) !== 0) throw Error();
  console.log("Muted reconnect, unpair and Mac host shutdown passed.");
} catch {
  // Playwright failures can embed a full URL or DOM text. Report only the stage.
  console.error("Web-to-menu smoke failed during " + stage + ".");
  if (phone) {
    const state = await phone.evaluate(() => ({
      phase: document.body.dataset.state,
      replies: window.smokeReplies?.slice(-10).map(({path,status}) => [path,status]),
      input: window.smokeTracks?.map(t => t.readyState),
    })).catch(() => undefined);
    console.error(state);
  }
  process.exitCode = 1;
} finally {
  if (host.exitCode === null) remote(`touch ${dir}/stop`);
  await browser?.close();
  if (host.exitCode === null && await Promise.race([exit, delay(4000, "timeout", {ref:false})]) === "timeout") host.kill();
  remote(`rm -rf ${dir}`);
}
