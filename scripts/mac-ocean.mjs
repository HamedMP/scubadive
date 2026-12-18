// Render one still from our web client so the Mac window needs no WebGL runtime.
import {chromium} from "playwright-core";
const browser = await chromium.launch({executablePath:process.env.CHROMIUM});
try {
  const page = await browser.newPage({viewport:{width:1840,height:1280},reducedMotion:"reduce"});
  await page.setContent(`<style>body{margin:0}canvas{position:absolute;inset:0;width:100%;height:100%}</style>
    <canvas id="ocean"></canvas><canvas id="reef"></canvas><button hidden id="motion"></button>`);
  for (const path of ["web/ocean.js","web/reef.js"]) await page.addScriptTag({path,type:"module"});
  await page.waitForSelector("body.paused canvas#ocean:visible",{timeout:5000});
  await page.screenshot({path:"mac/Menu/Ocean.jpg",quality:94});
} finally {
  await browser.close();
}
