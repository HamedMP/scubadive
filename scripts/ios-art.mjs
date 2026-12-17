import {chromium} from "playwright-core";
import {readFile,mkdir,writeFile} from "node:fs/promises";
const root="ios/Scubadive/Assets.xcassets";
const icon=root+"/AppIcon.appiconset", ocean=root+"/Ocean.imageset";
async function catalog(path,images) {
  await mkdir(path,{recursive:true});
  await writeFile(path+"/Contents.json",JSON.stringify({images,info:{author:"xcode",version:1}},null,2)+"\n");
}
await catalog(root);
await catalog(icon,[{filename:"AppIcon.png",idiom:"universal",platform:"ios",size:"1024x1024"}]);
await catalog(ocean,[{filename:"Ocean.jpg",idiom:"universal",scale:"1x"}]);
const browser=await chromium.launch({executablePath:process.env.CHROMIUM});
try {
  const page=await browser.newPage({viewport:{width:900,height:1950},reducedMotion:"reduce"});
  await page.setContent('<style>body{margin:0}canvas{position:absolute;inset:0;width:100%;height:100%}</style><canvas id="ocean"></canvas><canvas id="reef"></canvas><button hidden id="motion"></button>');
  for(const path of ["web/ocean.js","web/reef.js"])await page.addScriptTag({path,type:"module"});
  await page.waitForTimeout(500);
  if(!await page.evaluate(()=>document.querySelector("#ocean").getContext("webgl")!==null))throw Error("WebGL required");
  await page.screenshot({path:ocean+"/Ocean.jpg",quality:91});
  const mask=(await readFile("web/favicon.svg","utf8")).match(/<path[^>]+>/)[0];
  await page.setViewportSize({width:1024,height:1024});
  await page.setContent(`<style>body{margin:0;background:radial-gradient(ellipse at 42% -20%,#00a4ac 0%,#006379 36%,#002645 75%,#001d31 100%);height:100vh;display:grid;place-items:center}svg{width:93%;filter:drop-shadow(0 16px 30px #00233559)}</style><svg viewBox="0 0 64 64">${mask}</svg>`);
  await page.screenshot({path:icon+"/AppIcon.png"});
}finally{await browser.close()}
