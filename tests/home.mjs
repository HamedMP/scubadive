// Run after scripts/bundle.mjs with node tests/home.mjs --preview.
import assert from "node:assert/strict";
import { chromium } from "playwright-core";
import { readFile } from "node:fs/promises";
import { preview } from "./preview.mjs";
import { checkAppIcons } from "./app-icons.mjs";

assert(process.argv.includes("--preview"), "Use --preview to test local assets");
const guides = JSON.parse(await readFile("target/worker-assets/docs/search.json", "utf8"));
const browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
try {
  await checkAppIcons(browser);
  for (const [site, readme] of [["scan", "iphone-live"], ["live", "mac-home"], ["mac-bubble", "mac-bubble"]]) {
    assert.ok((await readFile("target/worker-assets/shots/" + site + ".png")).equals(
      await readFile("docs/images/" + readme + ".png")), "Mismatched screenshot for " + readme);
  }
  for (const width of [320, 390, 950, 1280, 1790]) {
    const reduced = width === 320 || width === 950;
    const page = await browser.newPage({
      isMobile: width < 590,
      hasTouch: width < 590,
      viewport: { width, height: 844 },
      reducedMotion: reduced ? "reduce" : "no-preference",
    });
    page.setDefaultTimeout(5000);
    const errors = [];
    page.on("pageerror", error => errors.push(error.message));
    await page.addInitScript(() => document.addEventListener("securitypolicyviolation", e => {
      console.error("Blocked by CSP", e.blockedURI);
    }));
    page.on("console", m => { if (m.text().startsWith("Blocked by CSP")) errors.push(m.text()); });
    await preview(page);
    let signaling = 0;
    await page.routeWebSocket(/^wss:/, socket => {
      signaling++;
      socket.close();
    });
    if (width === 320) await page.addInitScript(() => {
      const get = HTMLCanvasElement.prototype.getContext;
      HTMLCanvasElement.prototype.getContext = function(type, ...args) {
        return type.startsWith("webgl") ? null : get.call(this, type, ...args);
      };
    });
    // Step the real WebGL waves explicitly. Continuous software rendering
    // can otherwise starve Chromium's input processing on CI runners.
    if (!reduced) {
      await page.clock.install();
      await page.clock.pauseAt(Date.now() + 1000);
    }
    await page.goto("https://scubadive.dev/", { waitUntil: "networkidle" });
    assert.equal((await page.locator("#top").boundingBox()).y, 0);
    assert.equal(await page.evaluate(() => document.body.scrollWidth), width);
    assert.equal(await page.locator("#qr").count(), 0);
    const links = await page.locator("footer a, nav a").evaluateAll(nodes => nodes.map(a => a.pathname));
    for (const { path } of guides) assert.ok(links.includes(path), path);
    const asset = "Scubadive-macOS-arm64.zip";
    const url = "https://github.com/HamedMP/scubadive/releases/download/v0.1.0-alpha.7/" + asset;
    for (const section of ["nav", ".hero", "#download"]) {
      const button = page.locator(section + " a.mac-download");
      assert.equal(await button.getAttribute("href"), url);
      assert.equal(await button.getAttribute("download"), asset);
      assert.equal(await button.locator('img[src="/shots/badge.png"]').count(), 1);
    }
    assert.equal(await page.locator('.brand img[src="/shots/badge.png"]').count(), 2);
    // Offscreen screenshots load lazily in production. Check every asset here.
    await page.evaluate(() => Promise.all(Array.from(document.images, img => {
      img.loading = "eager";
      return img.decode();
    })));
    assert.equal(await page.evaluate(() => [...document.images].filter(img => !img.naturalWidth).map(img => img.src).join()), "");
    if (width <= 740) {
      const reply = await page.locator("#canvas .reply").boundingBox();
      const button = await page.locator("#canvas .pill").boundingBox();
      assert.ok(reply.y + reply.height < button.y, "Screenshot obscures Explore Canvas");
    }
    const check = async (target, key, value) => assert.equal(await page.getAttribute(target, key), String(value));
    await check("#pause", "aria-pressed", reduced);
    await page.click("#water");
    // AudioContext.resume() can finish after the click returns.
    await page.locator('#water[aria-pressed="true"]').waitFor();
    await page.click("#water");
    await check("#water", "aria-pressed", false);
    await page.click("#listen");
    await check("#listen", "aria-pressed", true);
    if (!reduced) {
      if (await page.locator(".surface canvas.ready").count()) {
        await page.clock.fastForward(50);
        await page.evaluate(() => window.addEventListener("lagoonsplash", () => document.body.dataset.splashed = "true"));
        await page.mouse.click(width / 2, 675);
        await check("body", "data-splashed", true);
        await page.clock.fastForward(50);
      }
      await page.click("#pause");
      await check("#pause", "aria-pressed", true);
      await page.clock.resume();
    }
    if (width < 590) {
      await page.click(".menu");
      await page.click("#links a:first-child");
      await check(".menu", "aria-expanded", false);
    }
    await page.click(width < 740 ? ".mobchoice button:last-child" : '[data-layer="1450"]');
    await check(".mac","data-state","done");
    await page.click(".status");
    await page.click(width < 740 ? ".mobchoice button:first-child" : '[data-layer="1449"]');
    await check(".mac","data-state","declined");
    await page.click(".examples button:nth-of-type(2)");
    await page.click(".status");
    await check(".mac","data-state","done");
    await page.click(".note button");
    await page.click("[role=switch]");
    await check("[role=switch]", "aria-checked", false);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
    assert.equal(signaling, 0, "The landing page must not start pairing");
    await page.locator("#browserPair").click();
    await page.waitForURL("https://scubadive.dev/pair");
    await page.locator(width < 590 ? "#entry" : "#qr").waitFor();
    assert.equal(await page.locator("#top").count(), 0);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
    assert.deepEqual(errors, []);
    console.log("Landing preview passed at", width, "px");
    await page.close();
  }
} finally {
  await browser.close();
}
