// The same loopback relay the Mac menu embeds, paired with the hosted phone.
// Test the menu's UI events using synthetic frames. The discard host has
// no access to the display. Rust tests separately exercise capture revocation.
import {spawn} from "node:child_process";
import {existsSync} from "node:fs";
import {createInterface} from "node:readline";
import assert from "node:assert/strict";
import {chromium} from "playwright-core";

const executable = process.env.HOME + "/.cache/ms-playwright/chromium_headless_shell-1255/chrome-headless-shell-linux64/chrome-headless-shell";
const browser = await chromium.launch({
  executablePath: existsSync(executable) ? executable : undefined,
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
  await phone.goto(invite);
  await event("SCUBA approve");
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
  await share(false);
  await phone.waitForSelector("#viewer",{state:"hidden"});
  await phone.locator("#end").click();
  console.log("Menu relay passed. Share, revoke during voice, re-share, reconnect, revoke.");
} catch (error) {
  console.error(error.message.replace(/[0-9a-f]{48,}/g,"…").slice(0,400));
  process.exitCode = 1;
} finally {
  if (host.exitCode === null) host.kill("SIGTERM");
  await browser.close();
}
