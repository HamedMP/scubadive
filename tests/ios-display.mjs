// Exercise the deployed browser receiver against an already booted, dedicated
// test simulator. Only a synthetic canvas is shared. Keep QR and digits in pipes.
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
const browser=await chromium.launch({executablePath:CHROMIUM});
try {
  const page=await browser.newPage();
  await page.addInitScript(()=>{
    navigator.mediaDevices.getDisplayMedia=async ()=>{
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
  await page.goto("https://scubadive.dev/pair");
  await page.waitForSelector("#qr");
  const code=(await page.locator("#manual").textContent()).replaceAll(" ","");
  if(!/^[A-F0-9]{20}$/.test(code))throw Error("Invalid invitation");
  const answer=remote(`dir="$(documents)/Documents"
mkdir -p "$dir"
cd "$dir"
for item in answer invite result; do
  if [[ -f "scuba-test-$item" ]]; then mv "scuba-test-$item" "scuba-test-$item.prev"; fi
done
printf %s ${code} > scuba-test-invite
xcrun simctl launch --terminate-running-process "$sim" "$bundle" --scuba-display-test >/dev/null
for i in {1..120}; do
  if [[ -s scuba-test-answer ]]; then cat scuba-test-answer; exit 0; fi
  sleep .1
done
exit 1`);
  if(!/^\d{6}$/.test(answer))throw Error("No simulated approval");
  await page.locator("#digits").fill(answer);
  await page.locator("#confirm button").click();
  await page.waitForSelector("#share");
  if (process.argv.includes("--screenshots")) {
    await page.waitForTimeout(1200);
    remote('xcrun simctl io "$sim" screenshot target/paired-test.png');
  }
  await page.locator("#share").click();
  console.log("Paired and granted simulated display.");
  const status=()=>remote('cat "$(documents)/Documents/scuba-test-result" 2>/dev/null || true');
  for(let i=0;i<25;i++){
    await page.waitForTimeout(500);
    const result=status();
    if(result==="FRAMES")break;
    if(result || i===24)throw Error(result || "No screen images");
  }
  remote('xcrun simctl io "$sim" screenshot target/display-test.png && sips -Z 760 target/display-test.png --out target/display-preview.png >/dev/null');
  await page.locator("#share").click();
  await page.waitForTimeout(700);
  assert.equal(status(),"PASS");
  if (process.argv.includes("--screenshots")) {
    remote('xcrun simctl launch --terminate-running-process "$sim" "$bundle" >/dev/null; sleep 2; xcrun simctl io "$sim" screenshot target/welcome-test.png');
  }
  console.log("Passed: auto-open, multiple 1280px frames, and stop sharing.");
}finally{await browser.close()}
