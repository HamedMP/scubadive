// Render just the water. The Mac app draws the moving shoals in SwiftUI.
import {chromium} from "playwright-core";
const browser = await chromium.launch({executablePath:process.env.CHROMIUM});
try {
  const page = await browser.newPage({viewport:{width:1840,height:1280},reducedMotion:"reduce"});
  await page.setContent(`<style>body{margin:0}canvas{position:absolute;inset:0;width:100%;height:100%}</style>
    <body class="paused"><canvas id="ocean"></canvas></body>`);
  await page.addScriptTag({path:"web/ocean.js",type:"module"});
  await page.waitForSelector("body.paused canvas#ocean:not([hidden]):visible",{timeout:5000});
  await page.screenshot({path:"mac/Menu/Ocean.jpg",quality:94});
} finally {
  await browser.close();
}
