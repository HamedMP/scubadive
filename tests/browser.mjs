import {readFile} from "node:fs/promises";
import {preview, localSignaling} from "./preview.mjs";
// Launch two clean browser contexts against the real public client.
// Pair with the loopback discard sink, never with an existing user session.
import {spawn} from "node:child_process";
import {createInterface} from "node:readline";
import {once} from "node:events";
import assert from "node:assert/strict";
const {chromium} = await import(process.env.PLAYWRIGHT || "playwright-core");
const host = spawn("./target/debug/scubadive", ["test","--web"],{stdio:["pipe","ignore","pipe"]});
const exited = once(host,"exit");
let browser;
try {
  let local,remote;
  const lines=createInterface({input:host.stderr});
  for await (const line of lines) {
    if(line.startsWith("Private host tab: ")) local=line.slice(18);
    if(line.startsWith("https://scubadive.dev/pair#")) {remote=line;break}
  }
  assert.ok(local && remote);
  const args = ["--use-fake-device-for-media-stream","--use-fake-ui-for-media-stream"];
  if (process.argv.includes("--local")) {
    // Both endpoints are inside this runner. Multicast DNS can be unavailable
    // on a hosted VM. These flags never apply to service-backed tests.
    args.push("--allow-loopback-in-peer-connection", "--disable-features=WebRtcHideLocalIpsWithMdns");
  }
  browser = await chromium.launch({executablePath: process.env.CHROMIUM,args});
  // Keep the pairing/audio test off the software-rendered ocean on CI.
  // tests/home.mjs separately exercises motion and the WebGL fallback.
  const media=process.argv.includes("--local") ? {reducedMotion:"reduce"} : {};
  const laptop=await browser.newPage(media);
  const phone=await browser.newPage({...media,viewport:{width:390,height:844},isMobile:true,hasTouch:true});
  const assetErrors = [];
  for (const page of [phone,laptop]) {
    await preview(page);
    if (process.argv.includes("--local")) await localSignaling(page);
    page.on("console",m=>{if(m.text().startsWith("Test ICE ")) console.log(page===phone?"phone":"laptop",m.text()); if(m.type()==="error") console.log("console",m.text().replace(/[0-9a-f]{48,}/g,"…").slice(0,200))});
    page.on("response", r => {
      if (r.ok()) return;
      const path = new URL(r.url()).pathname;
      if (["document","stylesheet","script"].includes(r.request().resourceType())) assetErrors.push([path,r.status()]);
      console.log("response", r.status(), path);
    });
    page.on("pageerror",error=>console.log("JS error",error.name,error.message.replace(/[0-9a-f]{48,}/g,"…")));
    page.on("websocket",socket=> {
      socket.on("framereceived",({payload})=>console.log(page===phone?"phone":"laptop","signal",payload.length));
      socket.on("socketerror",()=>console.log("signal error"));
    });
  }
  let posted=0;
  phone.on("request", r=>{if(r.method()==="POST"&&r.url().startsWith("https://scubadive.dev/"))posted++});
  await laptop.goto(local);
  await laptop.locator("#qr").waitFor();
  await phone.addInitScript(() => {
    window.RTCPeerConnection = class extends RTCPeerConnection {
      constructor(...args) {
        super(...args);
        this.addEventListener("datachannel", e => {
          if (e.channel.label === "control") window.testChannel = e.channel;
        });
      }
    };
  });
  await phone.goto(remote);
  console.log("loaded",await laptop.title(),await phone.title(),await phone.evaluate(()=>[document.body.dataset.state,document.querySelector("#hint")?.textContent]));
  await phone.waitForFunction(()=>document.querySelector("#code").textContent.length===6);
  assert.equal(await phone.evaluate(()=>location.hash),"");
  const code=await phone.locator("#code").textContent();
  await laptop.locator("#digits").waitFor();
  await laptop.locator("#digits").fill(code);
  await laptop.locator("#confirm button").click();
  try{
    await phone.waitForSelector('body[data-state="muted"]',{timeout:45000});
  }catch(e){
    console.log("host",await laptop.locator("#status").textContent(),"phone",await phone.locator("#title").textContent());throw e;
  }
  console.log("WebRTC pairing passed");
  await phone.screenshot({path:"/tmp/scubadive-muted.png"});
  for(let i=0;i<2;i++){
    const audio=laptop.waitForResponse(r=>r.url().endsWith("/audio")&&r.status()===204,{timeout:10000});
    await phone.locator("#toggle").click();
    await audio;
    await phone.waitForTimeout(1400);
    assert.ok(await phone.locator('body[data-state="live"]').count());
    const muted=laptop.waitForResponse(r=>r.url().endsWith("/mute")&&r.status()===204);
    await phone.locator("#toggle").click();
    await muted;
  }
  assert.equal(posted,0);
  const restored = async () => {
    await phone.waitForSelector('body.online[data-state="muted"] #toggle:enabled',{timeout:35000});
    assert.equal(await phone.locator("#code").textContent(),"");
  };
  await phone.reload();
  await restored();
  assert.ok(await phone.evaluate(()=>!/[a-f0-9]{64}/.test(JSON.stringify(localStorage))));
  const afterReload = laptop.waitForResponse(r=>r.url().endsWith("/audio")&&r.status()===204,{timeout:10000});
  await phone.locator("#toggle").click();
  await afterReload;
  console.log("Phone reload with native host and fresh microphone turn passed");
  await phone.locator("#end").click();
  const status=await Promise.race([exited,new Promise(r=>setTimeout(()=>r([]),4000))]);
  assert.equal(status[0],0);
  // Never capture the actual desktop. Simulate a cancelled picker, then a
  // high detail canvas stream large enough to exercise multi-packet JPEGs.
  await laptop.addInitScript(() => {
    let first = true;
    navigator.mediaDevices.getDisplayMedia = async options => {
      if (options.audio !== false) throw Error("Unexpected desktop audio request");
      if (first) {
        first = false;
        throw new DOMException("Cancelled", "NotAllowedError");
      }
      const canvas = document.createElement("canvas");
      canvas.width = 1600;
      canvas.height = 900;
      const ctx = canvas.getContext("2d");
      const draw = () => {
        for (let i=0; i<2000; i++) {
          ctx.fillStyle = i % 2 ? "pink" : "teal";
          ctx.fillRect(Math.random()*1600,Math.random()*900,80,40);
        }
      };
      draw();
      const stream = canvas.captureStream(6);
      window.testTrack = stream.getVideoTracks()[0];
      const timer = setInterval(() => window.testTrack.readyState === "live" ? draw() : clearInterval(timer),150);
      return stream;
    };
  });
  await laptop.goto("https://scubadive.dev/");
  await laptop.locator("#download").waitFor();
  assert.ok(await laptop.locator("#qr").isHidden());
  await laptop.locator("#browserPair").click();
  await laptop.waitForURL("https://scubadive.dev/pair");
  await phone.goto("https://scubadive.dev/pair");
  await laptop.locator("#qr").waitFor();
  await phone.locator("#entry").waitFor();
  await laptop.screenshot({path:"/tmp/scuba-home.png",mask:[laptop.locator("#qr"),laptop.locator("#manual")],maskColor:"#ddf6f7"});
  await phone.screenshot({path:"/tmp/scuba-enter.png"});
  await laptop.locator("#water").click();
  assert.equal(await laptop.locator("#water").getAttribute("aria-pressed"),"true");
  const manual = await laptop.locator("#manual").textContent();
  await phone.locator("#entry").fill(manual);
  await phone.locator("#submitCode").click();
  await phone.waitForFunction(()=>document.querySelector("#code").textContent.length===6);
  await laptop.locator("#digits").fill(await phone.locator("#code").textContent());
  await laptop.locator("#confirm button").click();
  await phone.waitForSelector('body[data-state="muted"]',{timeout:30000});
  assert.ok(await phone.locator("#viewer").isHidden());
  assert.ok(await phone.locator("#screenHint").isVisible());
  await laptop.locator("#share").click();
  await laptop.waitForSelector("#sharing");
  assert.ok(await phone.locator("#viewer").isHidden());
  await laptop.locator("#share").click();
  await phone.waitForSelector("#view");
  assert.ok((await phone.locator("#view").boundingBox()).y > (await phone.locator("#toggle").boundingBox()).y);
  await phone.locator("#view").click();
  await phone.waitForSelector("#display");
  assert.ok(await phone.locator("#screenHint").isHidden());
  const display = phone.locator("#display");
  assert.deepEqual(await display.evaluate(el=>[el.width,el.height]),[1280,720]);
  // The fake desktop changes continuously. Updates should paint the same
  // canvas even if an individual network frame fails to decode.
  await display.evaluate(canvas => {
    const ctx = canvas.getContext("2d");
    const draw = ctx.drawImage.bind(ctx);
    window.testDraws = 0;
    ctx.drawImage = (...args) => { draw(...args); window.testDraws++; };
    const decode = HTMLImageElement.prototype.decode;
    HTMLImageElement.prototype.decode = function () {
      HTMLImageElement.prototype.decode = decode;
      window.testFailedFrame = true;
      return Promise.reject(new Error("Synthetic bad frame"));
    };
  });
  await phone.waitForFunction(() => window.testFailedFrame && window.testDraws >= 2);
  assert.equal((await display.boundingBox()).width,390);
  await phone.screenshot({path:"/tmp/scuba-web-viewing.png"});
  await phone.locator("#larger").click();
  assert.equal(await phone.locator("#resetZoom").textContent(),"150%");
  const area = await phone.locator("#viewport").boundingBox();
  await phone.mouse.move(area.x + area.width / 2, area.y + area.height / 2);
  await phone.mouse.down();
  await phone.mouse.move(area.x + area.width / 4, area.y + area.height / 2);
  await phone.mouse.up();
  assert.ok((await display.boundingBox()).x < -area.width / 4);
  await phone.locator("#resetZoom").click();
  assert.equal((await display.boundingBox()).width,390);
  // iPhone-style fallback when an element cannot enter native fullscreen.
  await phone.locator("#viewer").evaluate(el => { el.requestFullscreen = undefined; });
  await phone.locator("#expand").click();
  assert.deepEqual(await phone.locator("#viewer").boundingBox(),{x:0,y:0,width:390,height:844});
  assert.ok(await phone.locator("#viewMic").isVisible());
  await phone.locator("#expand").click();
  await phone.locator("#viewer").evaluate(el => { delete el.requestFullscreen; });
  for (const [width,height,top,bottom,side] of [[852,393,0,21,59],[667,320,0,21,44],[320,568,0,0,0],[375,635,47,34,0],[393,670,60,34,0],[430,742,60,34,0],[393,852,60,34,0]]) {
    await phone.setViewportSize({width,height});
    const fits = await phone.evaluate(([top,bottom,side])=>{
      for (const [edge,inset] of Object.entries({top,bottom,left:side,right:side})) {
        document.documentElement.style.setProperty("--safe-"+edge,inset+"px");
      }
      return ["display","view","toggle","end"].every(id=>{
        const r = document.getElementById(id).getBoundingClientRect();
        return r.width > 0 && r.left >= side && r.right <= innerWidth-side && r.top >= top && r.bottom <= innerHeight-bottom;
      });
    },[top,bottom,side]);
    if(!fits) console.log(await phone.evaluate(()=>[innerWidth,innerHeight,scrollY,...["session","viewer","display","view","toggle","end"].map(id=>[id,document.getElementById(id).getBoundingClientRect().toJSON()])]));
    assert.ok(fits,"Screen controls must fit "+width+"x"+height);
  }
  await phone.locator("#toggle").click();
  await phone.waitForSelector('body[data-state="live"]',{timeout:10000});
  await phone.waitForTimeout(1200);
  assert.ok(await phone.locator('body[data-state="live"]').count());
  assert.ok(await phone.locator("#display").isVisible());
  await laptop.locator("#share").click();
  await phone.waitForSelector("#viewer",{state:"hidden"});
  assert.equal(await display.evaluate(canvas => {
    const ctx = canvas.getContext("2d");
    return ctx.getImageData(0,0,canvas.width,canvas.height).data.some((n,i)=>i%4!==3 && n!==0);
  }),false,"Revoking screen access must clear the canvas");
  assert.equal(await laptop.evaluate(()=>window.testTrack.readyState),"ended");
  await phone.evaluate(() => {
    Object.defineProperty(document,"hidden",{value:true,configurable:true});
    document.dispatchEvent(new Event("visibilitychange"));
    window.testChannel.close();
  });
  await phone.waitForSelector('body[data-state="reconnecting"]');
  await phone.evaluate(() => {
    delete document.hidden;
    document.dispatchEvent(new Event("visibilitychange"));
  });
  await phone.waitForSelector('body.online[data-state="muted"] #toggle:enabled',{timeout:35000});
  await phone.locator("#toggle").click();
  await phone.waitForSelector('body[data-state="live"]',{timeout:10000});
  await phone.waitForTimeout(1400);
  assert.ok(await phone.locator('body[data-state="live"]').count());
  console.log("Simulated lock, WebRTC channel loss, rejoin and fresh microphone turn passed");
  await laptop.locator("#share").click();
  await phone.locator("#view").click();
  await phone.waitForSelector("#display");
  if (await phone.locator("#connection").count()) {
    await phone.getByRole("button",{name:"Disconnect", exact:true}).click();
    await phone.waitForSelector('body[data-state="disconnected"] #connection:enabled');
    await laptop.waitForFunction(()=>window.testTrack.readyState==="ended");
    await phone.reload();
    await phone.waitForSelector('body[data-state="disconnected"] #connection:enabled');
    assert.ok(await phone.locator("#toggle").isHidden());
    await phone.getByRole("button",{name:"Reconnect", exact:true}).click();
    await restored();
    await laptop.locator("#hostConnection").click();
    await laptop.reload();
    await laptop.waitForSelector('#hostConnection:text("Reconnect")');
    await phone.waitForSelector('body[data-state="reconnecting"]',{timeout:30000});
    await laptop.locator("#hostConnection").click();
    await restored();
    console.log("Both disconnect controls persisted through reload and reconnected muted.");
    // Reload also resets the synthetic picker to cancel its first request.
    await laptop.locator("#share").click();
    await laptop.waitForSelector("#sharing");
    await laptop.locator("#share").click();
    await phone.locator("#view").click();
    await phone.waitForSelector("#display");
  }
  await phone.goto("https://scubadive.dev/");
  await restored();
  await laptop.waitForFunction(()=>window.testTrack.readyState==="ended");
  assert.ok(await phone.locator("#display").isHidden());
  // Reopen the host first, with no live phone. Advance the application
  // clock beyond the old 15-minute expiry on both sides.
  await phone.goto("about:blank");
  for (const page of [phone,laptop]) {
    await page.addInitScript(() => {
      const now = Date.now;
      Date.now = () => now() + 60 * 60 * 1000;
    });
  }
  await laptop.reload();
  await laptop.waitForSelector("#resumeAudio");
  assert.ok(await laptop.locator("#share").isHidden());
  await phone.goto("https://scubadive.dev/pair");
  await laptop.waitForSelector("#share");
  await laptop.locator("#resumeAudio").click();
  await laptop.waitForSelector("#resumeAudio",{state:"hidden"});
  await restored();
  await phone.locator("#toggle").click();
  await phone.waitForSelector('body[data-state="live"]',{timeout:10000});
  await phone.waitForTimeout(1400);
  assert.ok(await phone.locator('body[data-state="live"]').count());
  await laptop.locator("#again").click();
  await phone.waitForSelector('body[data-state="offline"]',{timeout:10000});
  for (const page of [phone,laptop]) {
    assert.equal(await page.evaluate(()=>localStorage.getItem("scubadive.pair.v1")===null),true);
    await page.reload();
  }
  await laptop.waitForSelector("#qr");
  await phone.waitForSelector("#entry");
  console.log("Both browsers remembered the pairing across reloads. Desktop unpair cleared both.");
  assert.equal(posted,0);
  console.log("Screen consent, cancellation, live multi-packet frames, simultaneous mic and revocation passed");
  assert.equal(await laptop.locator("#water").getAttribute("aria-pressed"),"false");
  const imageURL=await laptop.locator('meta[property="og:image"]').getAttribute('content');
  assert.equal(new URL(imageURL).origin,"https://scubadive.dev");
  if (process.argv.includes("--preview")) {
    const path = new URL(imageURL).pathname;
    assert.match(path,/^\/[\w.-]+\.jpg$/);
    const image = await readFile("target/worker-assets" + path);
    const icon = await readFile("target/worker-assets/favicon.ico");
    assert.equal(image.readUInt16BE(),0xffd8);
    assert.equal(icon.readUInt32BE(),0x00000100);
  } else {
    const image=await laptop.request.get(imageURL);
    assert.equal(image.status(),200);
    assert.equal(image.headers()["content-type"],"image/jpeg");
    assert.equal((await phone.request.get("https://scubadive.dev/favicon.ico")).status(),200);
  }
  console.log("Water sound control, social image and favicon passed");
  console.log("Standalone desktop QR, mobile default entry and browser playback passed");
  assert.deepEqual(assetErrors, []);
  console.log("Two synthetic microphone turns, confirmed mute, no public HTTP voice posts, clean shutdown passed");
} catch(e) {
  console.error(e.name,e.message.split("\n")[0].replace(/[a-f0-9]{6,}/gi,"…").slice(0,180));
  process.exitCode=1;
} finally {
  if(browser) await browser.close();
  if(host.exitCode===null)host.kill("SIGTERM");
}
