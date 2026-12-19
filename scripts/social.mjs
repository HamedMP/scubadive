import {chromium} from "playwright-core";
import {readFile} from "node:fs/promises";
const browser=await chromium.launch({executablePath: process.env.CHROMIUM});
try{
  const page=await browser.newPage({viewport:{width:1200,height:630},reducedMotion:"reduce"});
  const badge = await readFile("web/shots/badge.png", "base64");
  await page.setContent(`<style>
  body{margin:0;color:white;background:#00243a;font-family:Arial,sans-serif}
  canvas{position:absolute;inset:0;width:100%;height:100%}
  main{position:absolute;inset:0;display:flex;flex-direction:column;justify-content:end;align-items:center;padding-bottom:94px;background:linear-gradient(transparent 27%,#001f3455 65%,#00102366)}
  h1{font-size:116px;letter-spacing:-7px;display:flex;gap:25px;align-items:center;margin:0;text-shadow:0 10px 24px #00283e50}
  h1 img{width:134px}p{font-size:35px;letter-spacing:-1px;margin:12px 0;color:#ccf6fa}
  </style><canvas id="ocean"></canvas><canvas id="reef"></canvas><button hidden id="motion"></button><main><h1><img alt="" src="data:image/png;base64,${badge}">Scubadive</h1><p>Your phone as a wireless microphone</p></main>`);
  for (const path of ["web/ocean.js","web/reef.js"])await page.addScriptTag({path,type:"module"});
  await page.locator("h1 img").evaluate(img=>img.decode());
  await page.waitForTimeout(500);
  await page.screenshot({path:"web/underwater-v1.jpg",quality:93});
}finally{await browser.close()}
