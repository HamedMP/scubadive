// The same loopback relay the Mac menu embeds, paired with the hosted phone.
// Test the menu's UI events using synthetic frames. The discard host has
// no access to the display. Rust tests separately exercise capture revocation.
import {spawn} from "node:child_process";
import {createInterface} from "node:readline";
import assert from "node:assert/strict";
import qr from "qrcode-generator";
import {createHash} from "node:crypto";
import {chromium} from "playwright-core";

const browser = await chromium.launch({
  executablePath: process.env.CHROMIUM,
  args:["--use-fake-device-for-media-stream","--use-fake-ui-for-media-stream"],
});
const host = spawn("./target/debug/scubadive", ["test","--menu"], {stdio:["pipe","ignore","pipe"]});
try {
  const events = createInterface({input:host.stderr})[Symbol.asyncIterator]();
  async function event(prefix) {
    for (;;) {
      const {value,done} = await events.next();
      if (done) throw Error("Menu helper exited");
      if (value.startsWith(prefix)) return value.slice(prefix.length);
    }
  }
  const relay = await event("SCUBA host ");
  const manual = await event("SCUBA manual ");
  const invite = await event("SCUBA invite ");
  const laptop = await browser.newPage();
  const phone = await browser.newPage({viewport:{width:393,height:810},isMobile:true,hasTouch:true});
  await laptop.goto(relay);
  await laptop.waitForFunction(()=>window.scubadiveReady);
  const bytes = await laptop.evaluate(() => {
    const c=document.createElement("canvas");
    c.width=640;
    c.height=360;
    const ctx=c.getContext("2d");
    ctx.fillStyle="#115e7a";
    ctx.fillRect(0,0,640,360);
    return c.toDataURL("image/jpeg").split(",")[1];
  });
  let sharing = false;
  await laptop.route(new URL(relay).origin + "/frame", route =>
    sharing ? route.fulfill({contentType:"image/jpeg",body:Buffer.from(bytes,"base64")}) : route.continue());
  async function share(enabled) {
    sharing = enabled;
    await laptop.evaluate(active => window.scubadiveScreen(active), enabled);
  }
  if (!invite.endsWith("#" + createHash("sha256").update(manual).digest("hex"))) {
    throw Error("Manual pairing code does not match QR");
  }
  if (process.argv.includes("--preview")) {
    await phone.route("https://scubadive.dev/**", route => {
      const path = new URL(route.request().url()).pathname;
      const file = path === "/" || path === "/pair" ? "/index.html" : path;
      if (!/^\/[\w.-]+\.(js|css|html|svg|ico|jpg)$/.test(file)) return route.abort();
      return route.fulfill({ path: "target/worker-assets" + file });
    });
  }
  // Serve a QR through an in-memory camera stream and test rejected access,
  // cancel, reacquire, decode and automatic camera shutdown.
  const matrix = qr(0,"M");
  matrix.addData(invite);
  matrix.make();
  const count = matrix.getModuleCount();
  const cells = Array.from({length:count},(_,y)=>Array.from({length:count},(_,x)=>matrix.isDark(y,x)));
  await phone.goto("https://scubadive.dev/");
  await phone.waitForSelector("#scan");
  await phone.evaluate(cells => {
    const original = navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
    let tries = 0;
    navigator.mediaDevices.getUserMedia = async constraints => {
      if (!constraints.video) return original(constraints);
      if (++tries === 1) throw new DOMException("Test", "NotAllowedError");
      const canvas = document.createElement("canvas");
      canvas.width = canvas.height = (cells.length + 8)*10;
      const ctx = canvas.getContext("2d");
      ctx.fillStyle = "white";
      ctx.fillRect(0,0,canvas.width,canvas.height);
      if (tries > 2) {
        ctx.fillStyle = "black";
        cells.forEach((row,y)=>row.forEach((dark,x)=>{
          if(dark)ctx.fillRect((x+4)*10,(y+4)*10,10,10);
        }));
      }
      const stream = canvas.captureStream(10);
      window.testCamera = stream.getVideoTracks()[0];
      return stream;
    };
  },cells);
  await phone.click("#scan");
  await phone.waitForSelector("#error");
  await phone.click("#scan");
  await phone.waitForFunction(()=>window.testCamera?.readyState==="live");
  await phone.click("#stopCamera");
  assert.equal(await phone.evaluate(()=>window.testCamera.readyState),"ended");
  const calls = [];
  const local = new URL(relay).origin;
  // No real Mac is involved. Simulate only its capabilities and app responses.
  await laptop.route(local+"/ping", route=>route.fulfill({status:204, headers:{"x-scubadive-skydive":"on","x-scubadive-input":"on","x-scubadive-voice-tools":"on"}}));
  await laptop.route(local+"/skydive/*", route => {
    if (route.request().url().endsWith("/skydive/mute")) assert.ok(+route.request().headers()["x-turn"] > 0);
    calls.push(new URL(route.request().url()).pathname);
    return route.fulfill({status:204});
  });
  const start = Date.now();
  await phone.click("#scan");
  await phone.waitForFunction(()=>document.querySelector("#code").textContent.length===6);
  assert.equal(await phone.evaluate(()=>window.testCamera.readyState),"ended");
  await event("SCUBA approve");
  console.log("Synthetic scan to Mac approval prompt in", Date.now()-start, "ms");
  const code = await phone.locator("#code").textContent();
  if (!/^\d{6}$/.test(code)) throw Error("Approval missing");
  host.stdin.write(code+"\n");
  await event("SCUBA paired");
  const connected = () => phone.waitForSelector('body.online[data-state="muted"]');
  await connected();
  assert.ok(await phone.locator("#viewer").isHidden());
  await phone.locator("#toggle").click();
  await phone.waitForSelector('body[data-state="live"]');
  await share(true);
  await phone.locator("#view").click();
  await phone.waitForSelector("#display");
  await share(false);
  await phone.waitForSelector("#viewer",{state:"hidden"});
  await phone.waitForTimeout(1400);
  assert.ok(await phone.locator('body[data-state="live"]').count());
  await share(true);
  await phone.reload();
  await connected();
  await phone.locator("#view").click();
  await phone.waitForSelector("#display");
  await phone.waitForSelector("#skydive");
  await laptop.route(local+"/start", route=>route.fulfill({status:412}), {times:1});
  await phone.click("#toggle");
  await phone.waitForSelector("#hint.important");
  assert.match(await phone.locator("#hint").textContent(),/already listening/);
  await share(false);
  await phone.waitForSelector("#viewer",{state:"hidden"});
  await phone.waitForSelector("#skydive");
  await phone.click("#toggle");
  await phone.waitForSelector('body[data-state="live"]');
  await phone.click("#skydive");
  await phone.click("#muteSkydive");
  await phone.waitForFunction(()=>document.querySelector("#skydiveMessage").textContent === "Skydive muted.");
  await connected();
  assert.deepEqual(calls.splice(0), ["/skydive/mute"]);
  await phone.click("#unmuteSkydive");
  await phone.waitForSelector('body[data-state="live"]');
  await phone.click("#skydive");
  await phone.click("#macInput");
  await phone.waitForFunction(()=>document.querySelector("#skydiveMessage").textContent.includes("Built-in microphone selected"));
  await connected();
  await phone.click("#phoneInput");
  await phone.waitForFunction(()=>document.querySelector("#skydiveMessage").textContent.includes("Phone input selected"));
  assert.deepEqual(calls.splice(0), ["/skydive/input-mac", "/skydive/input-phone"]);
  console.log("Both Mac input choices passed and left the phone muted.");
  await phone.click("#openSkydive");
  await phone.waitForFunction(()=>document.querySelector("#skydiveMessage").textContent.includes("requested"));
  await connected();
  await phone.click("#stopSkydive");
  await phone.click("#closeSkydive");
  assert.deepEqual(calls,["/skydive/open"]);
  await phone.click("#skydive");
  await phone.click("#stopSkydive");
  assert.ok(await phone.locator("#inputChoices").isHidden());
  await phone.click("#confirmStop");
  await phone.waitForFunction(()=>document.querySelector("#skydiveMessage").textContent.includes("Quit requested"));
  assert.deepEqual(calls,["/skydive/open","/skydive/stop"]);
  await phone.click("#closeSkydive");
  await phone.locator("#end").click();
  console.log("Menu relay passed. Share, revoke during voice, re-share, reconnect, revoke.");
} catch (error) {
  console.error(error.message.replace(/[0-9a-f]{48,}/g,"…").slice(0,400));
  process.exitCode = 1;
} finally {
  if (host.exitCode === null) host.kill("SIGTERM");
  await browser.close();
}
