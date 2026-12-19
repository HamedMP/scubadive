// Exercise the hosted experience with a fresh profile and no real device or API access.
import {chromium} from "playwright-core";
import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
import {preview} from "./preview.mjs";
const site="https://scubadive.dev";
const pages=JSON.parse(await readFile("target/worker-assets/docs/search.json","utf8"));
const browser=await chromium.launch({executablePath:process.env.CHROMIUM});
async function checkHeadline(page,width) {
  const shot=async label=>{
    if(process.env.HERO_SHOTS==="1") await page.screenshot({path:`target/headline-${width}-${label}.png`});
  };
  const heading=page.locator("#site h1");
  const layout=()=>heading.evaluate(el=>{
    const rects=[".spoken",".device-words",".promise",".start",".voice-sample"].map(selector=>{
      const {x,y,width,height}=document.querySelector(selector).getBoundingClientRect();
      return {x,y,width,height};
    });
    if(rects.some(r=>r.x<0||r.x+r.width>innerWidth)) throw Error("Hero text overflows");
    if(rects[2].y<rects[0].y+rects[0].height||rects[2].x!==rects[0].x||rects[2].height>rects[0].height)
      throw Error("Headline should have two aligned lines");
    const sample=rects[4];
    if(sample.y<=document.querySelector(".horizon").getBoundingClientRect().bottom ||
        sample.y+sample.height>=el.getBoundingClientRect().top)
      throw Error("The voice sample should sit between navigation and headline");
    return rects;
  });
  await page.evaluate(()=>document.fonts.ready);
  await page.locator(".voice-sample img").evaluate(img=>img.decode());
  assert.equal(await page.locator(".voice-sample").evaluate(el=>el.getAnimations({subtree:true}).length),0);
  const initial=await layout();
  await shot("computer");
  await page.emulateMedia({reducedMotion:"no-preference"});
  await page.locator('body:not(.paused) #motion[aria-label="Pause ocean animation"]').waitFor();
  const slot=heading.locator(".device-words");
  const visible=()=>slot.evaluate(el=>[...el.children].filter(w=>getComputedStyle(w).opacity!=="0").map(w=>w.textContent));
  assert.deepEqual(await slot.evaluate(el=>{
    const animations=el.getAnimations();
    const seek=t=>{
      for(const animation of animations) animation.currentTime=t;
      return Number(getComputedStyle(el).opacity);
    };
    for(const boundary of [3600,7200,10800]) {
      const out=seek(boundary-105), middle=seek(boundary), incoming=seek(boundary+65);
      if(!(out>0 && out<1 && middle<1e-6 && incoming>0 && incoming<1))
        throw Error("Expected a complete fade out before each new word enters");
    }
    return [1000,3599,3601,7199,7201,10799,11200].map(t=>{
      seek(t);
      return [...el.children].filter(w=>getComputedStyle(w).opacity!=="0").map(w=>w.textContent);
    });
  }),[["Mac"],["Mac"],["computer"],["computer"],["laptop"],["laptop"],["Mac"]]);
  await shot("mac");
  // Pause in both halves of a change, synchronously to avoid racing a render frame.
  for(const [t,name] of [[3500,"Mac"],[7280,"laptop"]]) {
    await slot.evaluate((el,time)=>{
      for(const animation of el.getAnimations()) animation.currentTime=time;
      document.getElementById("motion").click();
    },t);
    await page.locator("body.paused").waitFor();
    assert.ok(await slot.evaluate(el=>el.getAnimations().every(a=>a.playState==="paused")));
    assert.equal(await slot.evaluate(el=>getComputedStyle(el).opacity),"1");
    assert.deepEqual(await visible(),[name]);
    assert.deepEqual(await layout(),initial);
    if(name==="Mac") await page.locator("#motion").click();
  }
  await shot("paused");
  // Read the first resumed frame in the same browser task. A slow software
  // renderer can advance into the next word between Playwright requests.
  const resumed=await slot.evaluate(el=>{
    document.getElementById("motion").click();
    const words=[...el.children].filter(w=>getComputedStyle(w).opacity!=="0").map(w=>w.textContent);
    return {words, running: el.getAnimations().map(a=>a.playState)};
  });
  assert.deepEqual(resumed,{words:["laptop"],running:["running","running"]});
  await page.locator('body:not(.paused) #motion').waitFor();
  assert.deepEqual(await layout(),initial);
  await shot("resumed");
  await page.emulateMedia({reducedMotion:"reduce"});
  await page.locator('body.paused #motion').waitFor();
}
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
      const icon = page.locator("header h1 img");
      assert.equal(await icon.getAttribute("src"),"/favicon.svg");
      await icon.evaluate(img=>img.decode());
      await page.getByText("Explore Scubadive",{exact:true}).click();
    }
    await page.locator('#motion[aria-label="Play ocean animation"]').waitFor();
    assert.equal(await page.locator("#qr").isVisible(),false);
    assert.ok(await page.locator("#download").isVisible());
    const words = page.locator(".device-words span");
    assert.deepEqual(await words.evaluateAll(nodes => nodes.map(n=>getComputedStyle(n).opacity)),["0","1","0"]);
    assert.equal(await page.locator(".promise").evaluate(el=>getComputedStyle(el).opacity),"1");
    assert.match(await page.locator("#download").getAttribute("href"),/^https:\/\/github.com\/HamedMP\/scubadive\/releases\/download\/.+\.zip$/);
    if(width===320) {
      assert.ok(await page.locator("#surface canvas").isHidden());
      assert.match(await page.locator("#surface").evaluate(el=>getComputedStyle(el).backgroundImage),/surface\.jpg/);
    }
    await page.locator("#motion").click();
    await page.locator('#motion[aria-label="Pause ocean animation"]').waitFor();
    await page.locator("#motion").click();
    await checkHeadline(page,width);
    assert.equal(await page.locator("#shot[src],.paper img[src],.devices img[src]").count(),0,
      "Below-the-fold screenshots should wait until the visitor approaches them");
    await page.locator("#site .dive").click();
    await page.waitForFunction(()=>getComputedStyle(document.getElementById("surface")).opacity==="0");
    const header = page.locator("#site .horizon.submerged");
    await header.waitFor();
    assert.equal(await header.evaluate(el=>el.getBoundingClientRect().top),0);
    for (const [href,name] of [["https://github.com/HamedMP/scubadive","GitHub"],["https://x.com/scubadive_dev","X"]]) {
      for (const region of [header,page.locator("#site footer")]) {
        const link=region.getByRole("link",{name:new RegExp("Scubadive on "+name)});
        assert.equal(await link.getAttribute("href"),href);
        assert.ok(await link.locator("svg").isVisible());
        const rect=await link.boundingBox();
        assert.ok(rect.width>=44&&rect.height>=44&&rect.x>=0&&rect.x+rect.width<=width);
      }
    }
    const touchIcon = await page.locator('link[rel="apple-touch-icon"]').evaluate(async link => {
      const img = new Image();
      img.src = link.href;
      await img.decode();
      return [img.naturalWidth, img.naturalHeight];
    });
    assert.deepEqual(touchIcon, [180,180]);
    const badges = page.locator("#site .brand img,.voice-sample img,.glass,.demo-head img");
    assert.equal(await badges.count(),5);
    for(const badge of await badges.all()) {
      assert.equal(await badge.getAttribute("src"),"/shots/badge.png");
      await badge.scrollIntoViewIfNeeded();
      await badge.evaluate(img=>img.decode());
      assert.ok(await badge.evaluate(img=>img.naturalWidth===img.naturalHeight && img.width===img.height),
        "App avatar must retain its square aspect ratio");
    }
    assert.equal(await page.locator(".glass").evaluate(el=>getComputedStyle(el).animationName),"none");
    assert.ok(await page.locator(".live-demo li").evaluateAll(rows=>rows.every(row=>getComputedStyle(row).opacity==="1")));
    const cardGap=await page.locator(".live-demo").evaluate(card=>
      card.getBoundingClientRect().top-card.previousElementSibling.getBoundingClientRect().bottom);
    assert.ok(cardGap>=23.9,"Demo card touches the paragraph");
    if(process.env.HERO_SHOTS==="1") {
      await page.locator(".thought").evaluate(el=>window.scrollTo({top:el.getBoundingClientRect().top+scrollY-80,behavior:"instant"}));
      await page.screenshot({path:`target/demo-${width}.png`});
    }
    for(const key of ["phone","settings","history","guide","live"]) {
      await page.locator('[data-shot="'+key+'"]').click();
      assert.equal(await page.locator("#shot").getAttribute("src"),"/shots/"+key+".png");
      await page.locator("#shot").scrollIntoViewIfNeeded();
      await page.locator("#shot").evaluate(img=>img.decode());
      assert.ok(await page.locator("#shot").evaluate(img=>{
        const frame=img.parentElement.getBoundingClientRect();
        const rect=img.getBoundingClientRect();
        return frame.left>=0 && frame.right<=innerWidth && rect.left>frame.left && rect.right<frame.right &&
          rect.top>frame.top && rect.bottom<frame.bottom && getComputedStyle(img).objectFit==="contain" &&
          Math.abs(rect.height-rect.width*img.naturalHeight/img.naturalWidth)<1;
      }),"Full Mac window fits inside its frame at "+width);
      assert.equal(await header.evaluate(el=>el.getBoundingClientRect().top),0);
      if(process.env.HERO_SHOTS==="1" && key==="live") {
        await page.locator(".mac-preview").evaluate(el=>el.scrollIntoView({block:"center",behavior:"instant"}));
        await page.screenshot({path:`target/tour-${width}.png`});
      }
      assert.equal(await page.locator(".choices [aria-expanded=true]").count(),1);
      assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth),width);
    }
    for (const image of await page.locator(".paper img,.devices img").all()) {
      await image.scrollIntoViewIfNeeded();
      await image.waitFor({state:"visible"});
      await image.evaluate(img=>img.decode());
    }
    const links=await page.locator("#guides a").evaluateAll(anchors=>anchors.map(a=>a.pathname));
    for(const entry of pages) assert.ok(links.includes(entry.path),entry.path);
    assert.deepEqual(errors,[]);
    console.log("PASS homepage, device routing, motion controls, screenshots and guide links at",width);
    await page.close();
  }
  const page=await browser.newPage({viewport:{width:1280,height:768}, reducedMotion:"no-preference"});
  await preview(page);
  await page.goto(site+"/");
  const heading=page.getByRole("heading",{level:1,name:"Talk to your computer at the speed of your thoughts."});
  await heading.waitFor({timeout:7500});
  const sample=page.locator(".voice-sample");
  assert.ok(await sample.evaluate(el=>el.getAnimations({subtree:true}).length>0));
  await page.evaluate(()=>window.scrollTo({top:innerHeight*1.1,behavior:"instant"}));
  await page.locator(".descent.in-view .visor").waitFor({timeout:5000});
  assert.ok(Number(await page.locator("#metres").textContent())>0);
  assert.ok(Number(await page.locator("#air").textContent())<200);
  const nav=page.locator(".horizon");
  assert.ok(await nav.isHidden(),"The header must clear the mask");
  const diveTo=async progress=>{
    await page.evaluate(f=>{
      const strip=document.querySelector(".descent");
      window.scrollTo({top:strip.offsetTop+strip.offsetHeight*f,behavior:"instant"});
    },progress);
  };
  await diveTo(1);
  await page.locator(".horizon.submerged").waitFor();
  for (const selector of ["#surface","#meniscus"]) {
    assert.equal(await page.locator(selector).evaluate(el=>getComputedStyle(el).animationPlayState),"paused");
  }
  assert.ok(await page.locator(".visor").isHidden());
  await diveTo(.65);
  await page.locator(".descent.in-view .visor").waitFor();
  assert.ok(await nav.isHidden(),"The mask stays clear on the way back up");
  // The fixed motion control must not collapse the dive space or replay completed demo rows.
  const demo = page.locator(".live-demo");
  await demo.evaluate(el=>el.scrollIntoView({block:"center",behavior:"instant"}));
  await page.locator(".live-demo.play").waitFor();
  const top = await demo.evaluate(el=>el.getBoundingClientRect().top);
  await page.locator("#motion").click();
  await page.locator("body.paused").waitFor();
  assert.equal(await demo.evaluate(el=>el.getBoundingClientRect().top),top);
  assert.equal(await page.locator(".glass").evaluate(el=>getComputedStyle(el).animationPlayState),"paused");
  await page.locator("#motion").click();
  await page.locator("body:not(.paused)").waitFor();
  assert.equal(await demo.evaluate(el=>el.getBoundingClientRect().top),top);
  assert.ok(await demo.locator("li").evaluateAll(rows=>rows.every(row=>getComputedStyle(row).opacity==="1")));
  await page.evaluate(()=>window.scrollTo({top:0,behavior:"instant"}));
  await page.locator(".visor").waitFor({state:"hidden",timeout:5000});
  await page.locator(".horizon:not(.submerged)").waitFor();
  await page.waitForFunction(()=>typeof document.getElementById("motion")?.onclick==="function");
  await page.locator("#motion").click();
  await page.locator('body.paused #motion[aria-label="Play ocean animation"]').waitFor({timeout:7500});
  assert.ok(await sample.evaluate(el=>el.getAnimations({subtree:true}).every(a=>a.playState==="paused")));
  await page.close();
  console.log("PASS animated device names, dive mask gauges and pause");
} finally { await browser.close(); }
