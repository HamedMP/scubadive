// Exercise the hosted experience with a fresh profile and no real device or API access.
import {chromium} from "playwright-core";
import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
import {preview} from "./preview.mjs";
const site="https://scubadive.dev";
const pages=JSON.parse(await readFile("target/worker-assets/docs/search.json","utf8"));
const browser=await chromium.launch({executablePath:process.env.CHROMIUM});
try {
  for(const width of [1440,390,320]) {
    const mobile=width<600;
    const page=await browser.newPage({viewport:{width,height:width===320?568:850},
      isMobile:mobile,hasTouch:mobile,reducedMotion:"reduce"});
    page.setDefaultTimeout(7500);
    const errors=[];
    page.on("pageerror",error=>errors.push(error.message));
    page.on("websocket",()=>errors.push("Unrequested signaling connection"));
    page.on("response",response=>{if(response.status()>=400) errors.push(response.url())});
    page.on("requestfailed",request=>{if(!request.failure()?.errorText.includes("ERR_ABORTED")) errors.push(request.url())});
    await preview(page);
    if(width===320) await page.addInitScript(()=>{
      const get=HTMLCanvasElement.prototype.getContext;
      HTMLCanvasElement.prototype.getContext=function(type,...args) {
        return type.startsWith("webgl")?null:get.call(this,type,...args);
      };
    });
    await page.goto(site+"/");
    if(mobile) {
      await page.locator("#entry").waitFor();
      assert.equal(await page.locator("#surface").count(),0);
      await page.getByText("Explore Scubadive",{exact:true}).click();
    }
    await page.locator('#motion[aria-label="Play ocean animation"]').waitFor();
    assert.equal(await page.locator("#qr").isVisible(),false);
    assert.ok(await page.locator("#download").isVisible());
    assert.match(await page.locator("#download").getAttribute("href"),/^https:\/\/github.com\/HamedMP\/scubadive\/releases\/download\/.+\.zip$/);
    if(width===320) {
      assert.ok(await page.locator("#surface canvas").isHidden());
      assert.match(await page.locator("#surface").evaluate(el=>getComputedStyle(el).backgroundImage),/surface\.jpg/);
    }
    await page.locator("#motion").click();
    await page.locator('#motion[aria-label="Pause ocean animation"]').waitFor();
    await page.locator("#motion").click();
    await page.locator("#site .dive").click();
    await page.waitForFunction(()=>getComputedStyle(document.getElementById("surface")).opacity==="0");
    for(const key of ["phone","settings","guide","live"]) {
      await page.locator('[data-shot="'+key+'"]').click();
      assert.equal(await page.locator("#shot").getAttribute("src"),"/shots/"+key+".png");
      await page.locator("#shot").scrollIntoViewIfNeeded();
      await page.locator("#shot").evaluate(img=>img.decode());
      assert.equal(await page.locator(".choices [aria-expanded=true]").count(),1);
      assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth),width);
    }
    for (const image of await page.locator(".paper img,.devices img").all()) {
      await image.scrollIntoViewIfNeeded();
      await image.evaluate(img=>img.decode());
    }
    const links=await page.locator("#guides a").evaluateAll(anchors=>anchors.map(a=>a.pathname));
    for(const entry of pages) assert.ok(links.includes(entry.path),entry.path);
    assert.deepEqual(errors,[]);
    console.log("PASS homepage, device routing, motion controls, screenshots and guide links at",width);
    await page.close();
  }
} finally { await browser.close(); }
