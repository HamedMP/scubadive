// Rebuild the static hero fallback and the public link preview from the same wave field.
import {chromium} from "playwright-core";
import {readFile} from "node:fs/promises";
const browser = await chromium.launch({executablePath:process.env.CHROMIUM, args:["--enable-unsafe-swiftshader"]});
try {
  const page = await browser.newPage({viewport:{width:1600,height:1000}, reducedMotion:"reduce"});
  const badge = await readFile("web/shots/badge.png", "base64");
  await page.setContent(`<style>body{margin:0}canvas{width:100%;height:100%;position:absolute;inset:0}</style><canvas></canvas>`);
  const shader = await readFile("web/surface.js","utf8");
  await page.addScriptTag({type:"module",content:shader+'\nwindow.ready=!!startSurface(document.querySelector("canvas"));'});
  await page.waitForFunction(()=>window.ready,undefined,{timeout:8000});
  await page.screenshot({path:"web/surface.jpg",quality:86});
  await page.setViewportSize({width:1200,height:630});
  await page.evaluate(badge=>{
    document.body.insertAdjacentHTML("beforeend",`<style>
      main{position:absolute;inset:0;display:grid;place-items:center;align-content:center;gap:12px;padding-top:206px;
      background:linear-gradient(transparent 25%,#001f34a8 62%,#00102366);color:white;font-family:Arial,sans-serif}
      h1{font-size:106px;letter-spacing:-7px;display:flex;gap:22px;align-items:center;margin:0}
      h1 img{width:118px}p{font-size:37px;letter-spacing:-1px;margin:0;color:#e3fbff}
      </style><main><h1><img alt="" src="data:image/png;base64,${badge}">Scubadive</h1><p>Talk to your Mac.</p></main>`);
  },badge);
  await page.locator("h1 img").evaluate(img=>img.decode());
  await page.screenshot({path:"web/scubadive-live.jpg",quality:92});
} finally { await browser.close(); }
