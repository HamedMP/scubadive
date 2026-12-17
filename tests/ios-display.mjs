import {preview} from "./preview.mjs";
// Exercise the deployed browser receiver against an already booted, dedicated
// test simulator. Both PCM and the shared canvas are synthetic. Keep the
// invitation and approval digits out of logs, including on failure.
import {chromium} from "playwright-core";
import {execFileSync} from "node:child_process";
import assert from "node:assert/strict";
const {SIMULATOR,MAC,HERDR,SCUBA_DIR,CHROMIUM}=process.env;
assert.match(SIMULATOR,/^[A-F0-9-]{36}$/i);
assert.match(MAC,/^[a-z0-9][a-z0-9.@_-]+$/i);
for (const path of [HERDR,SCUBA_DIR]) assert.match(path,/^\/[a-z0-9._/-]+$/i);
function remote(script) {
  return execFileSync("ssh",[MAC,HERDR,"exec","-i","/bin/bash"],{
    input:`set -euo pipefail
umask 077
cd ${SCUBA_DIR}
sim=${SIMULATOR}
bundle=dev.scubadive.ios
documents() { xcrun simctl get_app_container "$sim" "$bundle" data; }
${script}`,encoding:"utf8",timeout:35000,
  }).trim();
}
remote('xcrun simctl install "$sim" target/DerivedData/Build/Products/Debug-iphonesimulator/Scubadive.app');
const browser=await chromium.launch({executablePath:CHROMIUM,args:["--mute-audio"]});
try {
  const page=await browser.newPage();
  await preview(page);
  await page.addInitScript(()=>{
    // Observe real scheduled Web Audio buffers rather than just counting
    // successful network replies. Keep only the test marker for each packet.
    const packets = window.scubaAudio = [];
    const start = AudioBufferSourceNode.prototype.start;
    AudioBufferSourceNode.prototype.start = function (...args) {
      const buffer = this.buffer;
      if (buffer?.length === 1920 && buffer.sampleRate === 24000 && buffer.numberOfChannels === 1) {
        const samples = buffer.getChannelData(0);
        const marker = samples[0] * 32768;
        packets.push(samples.every(value => value * 32768 === marker) ? marker : "mixed");
      }
      return start.apply(this, args);
    };
    navigator.mediaDevices.getUserMedia=async ()=>{throw Error("No device capture in this test")};
    navigator.mediaDevices.getDisplayMedia=async options=>{
      if (options.audio !== false) throw Error("Unexpected desktop audio request");
      const surface=document.createElement("canvas");
      surface.width=1280;
      surface.height=720;
      const ctx=surface.getContext("2d");
      let n=0;
      const draw=()=>{
        // A synthetic presentation with an animated depth profile. No
        // notifications or windows from the developer's desktop are captured.
        ctx.fillStyle="#f2f8f6";
        ctx.fillRect(0,0,1280,720);
        ctx.fillStyle="#0a736f";
        ctx.font="bold 28px sans-serif";
        ctx.fillText("FIELD NOTES     /     03",75,78);
        ctx.font="bold 72px sans-serif";
        ctx.fillStyle="#07314a";
        ctx.fillText("A blue whale’s dive",72,184);
        ctx.font="32px sans-serif";
        ctx.fillText("Depth beneath the surface",75,245);
        ctx.font="26px sans-serif";
        ctx.fillStyle="#296577";
        for (const [label,y] of [["0 m",330],["50 m",450],["100 m",570]]) {
          ctx.fillText(label,75,y+8);
          ctx.fillStyle="#cee4e6";
          ctx.fillRect(195,y,1000,3);
          ctx.fillStyle="#296577";
        }
        ctx.lineWidth=9;
        ctx.strokeStyle="#087e89";
        ctx.beginPath();
        ctx.moveTo(195,330);
        ctx.bezierCurveTo(340,330,355,570,555,570);
        ctx.bezierCurveTo(775,570,870,525,965,400);
        ctx.bezierCurveTo(1000,353,1060,330,1195,330);
        ctx.stroke();
        ctx.fillText("0 min",195,648);
        ctx.fillText("5 min",647,648);
        ctx.fillText("10 min",1100,648);
        ctx.beginPath();
        ctx.arc(224+6*Math.sin(++n/4),334,13,0,2*Math.PI);
        ctx.fillStyle="#f37a45";
        ctx.fill();
      };
      draw();
      setInterval(draw,160);
      return surface.captureStream(6);
    };
  });
  const status=()=>remote('cat "$(documents)/Documents/scuba-test-result" 2>/dev/null || true');
  async function waitForStatus(expected, timeout) {
    const until=Date.now()+timeout;
    do {
      await page.waitForTimeout(400);
      const result=status();
      if(result===expected) return;
      if(result.startsWith("FAIL ")) throw Error(result);
    } while(Date.now()<until);
    throw Error("Simulator timed out waiting for "+expected);
  }

  async function pair(display) {
    await page.goto("https://scubadive.dev/pair");
    await page.waitForSelector("#qr");
    const code=(await page.locator("#manual").textContent()).replaceAll(" ","");
    if(!/^[A-F0-9]{20}$/.test(code)) throw Error("Invalid invitation");
    const answer=remote(`dir="$(documents)/Documents"
mkdir -p "$dir"
cd "$dir"
for item in answer invite result; do
  if [[ -f "scuba-test-$item" ]]; then mv "scuba-test-$item" "scuba-test-$item.prev"; fi
done
printf %s ${code} > scuba-test-invite
xcrun simctl launch --terminate-running-process "$sim" "$bundle" ${display?"--scuba-display-test":"--scuba-browser-audio"} >/dev/null
for i in {1..120}; do
  if [[ -s scuba-test-answer ]]; then cat scuba-test-answer; exit 0; fi
  sleep .1
done
exit 1`);
    if(!/^\d{6}$/.test(answer))throw Error("No simulated approval");
    await page.waitForSelector("#digits");
    await page.locator("#digits").fill(answer).catch(()=>{throw Error("Could not enter simulator approval")});
    await page.locator("#confirm button").click();
    await page.waitForSelector("#share");
    await page.waitForFunction(()=>!!localStorage.getItem("scubadive.pair.v1"));
  }

  async function checkUnpaired() {
    await page.waitForFunction(()=>document.querySelector("#heading").textContent==="Disconnected" &&
      !localStorage.getItem("scubadive.pair.v1") && document.querySelector("#share").hidden,
      undefined,{timeout:10000});
  }

  // First use WebLink directly to inject PCM without opening the simulator
  // microphone. Then pair the full app for the auto-open and revoke checks.
  await pair(false);
  await waitForStatus("PASS",45000);
  await checkUnpaired();
  assert.deepEqual(await page.evaluate(()=>window.scubaAudio),
    [...Array(25).fill(-1), ...Array(25).fill(1)]);
  console.log("Passed: two 25-packet PCM turns, mute fences, restart and phone unpair.");

  await pair(true);
  if (process.argv.includes("--screenshots")) {
    await waitForStatus("READY",12000);
    await page.waitForTimeout(500);
    remote('xcrun simctl io "$sim" screenshot target/paired-test.png');
  }
  await page.locator("#share").click();
  console.log("Paired and granted simulated display.");
  await waitForStatus("FRAMES",25000);
  remote('xcrun simctl io "$sim" screenshot target/display-test.png && sips -Z 760 target/display-test.png --out target/display-preview.png >/dev/null');
  await page.locator("#share").click();
  await waitForStatus("PASS",45000);
  await checkUnpaired();
  if (process.argv.includes("--screenshots")) {
    remote('xcrun simctl launch --terminate-running-process "$sim" "$bundle" >/dev/null; sleep 2; xcrun simctl io "$sim" screenshot target/welcome-test.png');
  }
  console.log("Passed: auto-open, multiple 1280px frames, stop sharing and unpair.");
}finally{await browser.close()}
