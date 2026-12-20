// Run after scripts/bundle.mjs with node tests/home.mjs --preview.
import assert from "node:assert/strict";
import { chromium } from "playwright-core";
import { readFile } from "node:fs/promises";
import { preview } from "./preview.mjs";

assert(process.argv.includes("--preview"), "Use --preview to test local assets");
const guides = JSON.parse(await readFile("target/worker-assets/docs/search.json", "utf8"));
const browser = await chromium.launch({ executablePath: process.env.CHROMIUM });
try {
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
    await page.goto("https://scubadive.dev/", { waitUntil: "networkidle" });
    const scene = page.locator("#explore");
    assert.equal((await scene.boundingBox()).y, 0, "Empty space above the ocean");
    assert.equal(await page.evaluate(() => document.body.scrollWidth), width);
    const nav = await page.locator(".horizon").boundingBox();
    assert(nav.x >= 0 && nav.x + nav.width <= width);
    assert.equal(await page.locator(".links a:visible").count(), width < 590 ? 1 : 4);

    assert.equal(await page.locator("#qr").isVisible(), false);
    assert.match(await page.locator('#download a[href$=".zip"]').getAttribute("href"),
      /^https:\/\/github.com\/HamedMP\/scubadive\/releases\/download\/.+\.zip$/);
    const links = await page.locator("#guides a").evaluateAll(nodes => nodes.map(a => a.pathname));
    for (const { path } of guides) assert.ok(links.includes(path), path);
    assert.ok(await page.locator("#site h1").isVisible());
    // The observer preloads within 640 px of the viewport.
    for (const img of await page.locator("#site img[data-src], #site img[src^='/shots/']:not([src$='badge.png'])").all()) {
      const box = await img.boundingBox();
      if (box && box.y > 844 + 641) assert.equal(await img.getAttribute("src"), null);
    }

    const card = scene.locator(".bubble").first();
    if (reduced) {
      assert.equal(await card.evaluate(el => el.getAnimations().length), 0);
    } else {
      const motion = page.locator("#motion");
      const drift = () => card.evaluate(el =>
        el.getAnimations().find(a => a.animationName === "drift")?.playState);
      assert.equal(await drift(), "running");
      await motion.click();
      assert.equal(await drift(), "paused");
      await motion.click();
      assert.equal(await drift(), "running");
    }

    if (width === 950) {
      const phone = page.locator("[data-shot=phone]");
      await page.route("**/shots/phone.png", route => route.abort(), {times: 1});
      await phone.click();
      await page.getByText("Screenshot unavailable", {exact:false}).waitFor();
      await phone.click();
      await page.waitForFunction(() => document.querySelector("#shot").src.endsWith("/phone.png"));
      await page.locator("[data-shot=live]").click();
    }
    // Exercise rapid changes before the first image finishes decoding.
    await page.locator("[data-shot=phone]").click();
    await page.evaluate(() => {
      for (const key of ["history", "guide", "settings"]) {
        document.querySelector("[data-shot=" + key + "]").click();
      }
    });
    await page.waitForFunction(() => document.querySelector("#shot").src.endsWith("/settings.png"));
    await page.waitForFunction(() => document.body.classList.contains("away"));
    assert.equal(await page.locator("[data-shot][aria-expanded=true]").count(), 1);
    for (const key of ["guide", "phone", "history", "settings", "live"]) {
      await page.locator("[data-shot=" + key + "]").click();
      await page.waitForFunction(k => document.querySelector("#shot").src.endsWith("/" + k + ".png"), key);
      await page.locator("#shot").evaluate(img => img.decode());
      assert.equal(await page.locator(".choices [aria-expanded=true]").count(), 1);
      assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
    }
    // A crossfade removes its temporary clone, which would shift nth() locators.
    await page.locator("#site img.previous").waitFor({state:"detached"});
    for (const image of await page.locator("#site img").all()) {
      if (!await image.isVisible()) continue;
      // The cursor illustration floats continuously, so scroll without waiting for it to stop.
      await image.evaluate(img => img.scrollIntoView({block:"center",behavior:"instant"}));
      // IntersectionObserver sets src on a later frame after scrolling.
      await image.evaluate(async img => {
        while (!img.hasAttribute("src")) await new Promise(requestAnimationFrame);
        await img.decode();
      }, undefined, {timeout: 5000});
    }
    assert.equal(signaling, 0, "The landing page must not start pairing");
    await page.locator("#browserPair").click();
    await page.waitForURL("https://scubadive.dev/pair");
    await page.locator(width < 590 ? "#entry" : "#qr").waitFor();
    assert.equal(await page.locator("#site").count(), 0);
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), width);
    assert.deepEqual(errors, []);
    console.log("Landing preview passed at", width, "px");
    await page.close();
  }
} finally {
  await browser.close();
}
