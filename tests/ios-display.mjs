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
        ctx.fillStyle="#043758";
        ctx.fillRect(0,0,1280,720);
        ctx.fillStyle="#88ffde";
        ctx.font="70px sans-serif";
        ctx.fillText("Scubadive   /   Frame "+(++n),100,360);
        for(let i=0;i<200;i++) ctx.fillRect(Math.random()*1280,Math.random()*180,4,36);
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
  console.log("Passed: auto-open, multiple 1280px frames, and stop sharing.");
}finally{await browser.close()}
