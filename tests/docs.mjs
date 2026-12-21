import {chromium} from "playwright-core";
import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
const root = "target/worker-assets";
const pages = JSON.parse(await readFile(root+"/docs/search.json","utf8"));
const url = process.env.DOCS_ORIGIN || "https://scubadive.dev";
const screenshots = {
  "/docs/installation":"live",
  "/docs/permissions":"guide",
  "/docs/pairing":"phone",
  "/docs/live":"settings",
  "/docs/phone-live":"scan",
  "/docs/canvas":"canvas",
  "/docs/screen":"annotated-fish",
};
const browser = await chromium.launch({executablePath:process.env.CHROMIUM});
try {
  for(const width of [1380,390,320]) {
    const page=await browser.newPage({viewport:{width,height:840},colorScheme:width===390?"dark":"light",
      permissions:["clipboard-read","clipboard-write"]});
    page.setDefaultTimeout(4000);
    const errors=[];
    page.on("pageerror",error=>errors.push(error.message));
    page.on("response",response=>{if(response.status()>=400) errors.push(response.url())});
    if(!process.env.DOCS_ORIGIN) await page.route("**/*",route=>{
      const path=new URL(route.request().url()).pathname;
      if(!/^\/docs(?:\/[a-z.-]+)?$|^\/(?:Bricolage\.woff2|caustics\.svg|favicon\.svg|apple-touch-icon\.png|scubadive-live\.jpg|shots\/[a-z-]+\.png)$/.test(path))return route.abort();
      return route.fulfill({path:root+path+(path.includes(".")?"":".html")});
    });
    for(const entry of pages) {
      const response=await page.goto(url+entry.path);
      assert.equal(response.status(),200);
      assert.equal(await page.locator("article h1").textContent(),entry.title);
      assert.equal(await page.locator("nav [aria-current]").getAttribute("href"),entry.path);
      if (entry.path==="/docs") {
        const links = await page.locator("article a").evaluateAll(anchors=>anchors.map(a=>a.pathname));
        for (const other of pages) if (other.path!==entry.path) assert.ok(links.includes(other.path),other.path);
      }
      if (screenshots[entry.path]) {
        const src = "/shots/"+screenshots[entry.path]+".png";
        const image = page.locator(`article figure a[href="${src}"] img[src="${src}"]`);
        await image.scrollIntoViewIfNeeded();
        await image.evaluate(img=>img.decode());
        assert.ok(await image.evaluate(img=>img.alt.length>20 && img.naturalWidth===Number(img.getAttribute("width")) &&
          img.naturalHeight===Number(img.getAttribute("height")) && img.width<=img.closest("article").clientWidth),src);
        assert.ok((await image.locator("xpath=ancestor::figure/figcaption").innerText()).length>20,src);
      }
      await page.evaluate(()=>document.fonts.ready);
      assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth),width,entry.path);
      if(process.env.DOCS_PREVIEW && entry.path==="/docs") await page.screenshot({path:"target/guide-"+width+".png"});
    }
    if (width===1380 && !process.env.DOCS_ORIGIN) {
      // Hold the first fetch so both shortcuts land before the index is ready.
      let requests=0;
      const started=Promise.withResolvers(), release=Promise.withResolvers();
      await page.route("**/docs/search.json", async route=>{
        requests++;
        started.resolve();
        await release.promise;
        await route.fulfill({json:pages});
      });
      await page.keyboard.press("Control+k");
      await started.promise;
      await page.keyboard.press("Control+k");
      release.resolve();
      await page.locator("#results a").first().waitFor();
      assert.equal(requests,1);
      await page.keyboard.press("Escape");
    }
    await page.keyboard.press("Control+k");
    const box=page.getByRole("searchbox");
    await box.fill("nonexistentXYZ");
    await page.getByText("No matches.",{exact:false}).waitFor();
    await box.fill("canvas");
    await page.locator("#results a").first().waitFor();
    await box.press("Enter");
    await page.waitForURL(url+"/docs/canvas");
    await page.locator("#copy").click();
    await page.getByText("Copied",{exact:true}).waitFor();
    assert.match(await page.evaluate(()=>navigator.clipboard.readText()),/^# Write or draw/);
    if(width===1380 && !process.env.DOCS_ORIGIN) {
      // Use a rejected clipboard instead of returning an HTTP error.
      await page.evaluate(()=>{
        Object.defineProperty(navigator,"clipboard",{value:{writeText:async()=>{throw Error()}}});
      });
      await page.clock.install();
      await page.clock.pauseAt(new Date(Date.now()+3000));
      const button=page.locator("#copy");
      for(let i=0;i<2;i++) {
        await button.evaluate(el=>el.onclick());
        assert.equal(await button.textContent(),"Select Copy");
        await page.clock.fastForward(1100);
      }
      assert.equal(await button.textContent(),"Select Copy");
      await page.clock.fastForward(1000);
      assert.equal(await button.textContent(),"Copy page");
      await page.clock.resume();
    }
    if(width<780) await page.locator("#menu").click();
    await page.locator('#sidebar a[href="/docs/pairing"]').click();
    await page.waitForURL(url+"/docs/pairing");
    assert.deepEqual(errors,[]);
    await page.close();
    console.log("PASS",pages.length,"guides, search, clipboard and navigation at",width);
  }
} finally { await browser.close(); }
