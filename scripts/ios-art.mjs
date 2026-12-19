import {chromium} from "playwright-core";
import {readFile,mkdir,writeFile} from "node:fs/promises";
const root="ios/Scubadive/Assets.xcassets";
const icon=root+"/AppIcon.appiconset", ocean=root+"/Ocean.imageset";
async function catalog(path,images) {
  await mkdir(path,{recursive:true});
  await writeFile(path+"/Contents.json",JSON.stringify({images,info:{author:"xcode",version:1}},null,2)+"\n");
}
const avatarOnly = process.argv.includes("--avatar-only");
if (!avatarOnly) {
  await catalog(root);
  await catalog(icon,[{filename:"AppIcon.png",idiom:"universal",platform:"ios",size:"1024x1024"}]);
  await catalog(ocean,[{filename:"Ocean.jpg",idiom:"universal",scale:"1x"}]);
}
const browser=await chromium.launch({executablePath:process.env.CHROMIUM});
try {
  const page=await browser.newPage({viewport:{width:900,height:1950},reducedMotion:"reduce"});
  if (!avatarOnly) {
    await page.setContent('<style>body{margin:0}canvas{position:absolute;inset:0;width:100%;height:100%}</style><canvas id="ocean"></canvas><canvas id="reef"></canvas><button hidden id="motion"></button>');
    for(const path of ["web/ocean.js","web/reef.js"])await page.addScriptTag({path,type:"module"});
    await page.waitForTimeout(500);
    if(!await page.evaluate(()=>document.querySelector("#ocean").getContext("webgl")!==null))throw Error("WebGL required");
    await page.screenshot({path:ocean+"/Ocean.jpg",quality:91});
    const mask=(await readFile("web/favicon.svg","utf8")).match(/<path[^>]+>/)[0];
    await page.setViewportSize({width:1024,height:1024});
    await page.setContent(`<style>body{margin:0;background:radial-gradient(ellipse at 42% -20%,#00a4ac 0%,#006379 36%,#002645 75%,#001d31 100%);height:100vh;display:grid;place-items:center}svg{width:93%;filter:drop-shadow(0 16px 30px #00233559)}</style><svg viewBox="0 0 64 64">${mask}</svg>`);
    await page.screenshot({path:icon+"/AppIcon.png"});
  }

  // Render the same app icon at avatar and browser sizes. Apple supplies
  // the corner mask for Home Screen icons, but the in-app image needs it too.
  const source = (await readFile(icon+"/AppIcon.png")).toString("base64");
  async function avatar(size, {rounded = true} = {}) {
    await page.setViewportSize({width:size,height:size});
    await page.setContent('<style>body{margin:0}img{display:block;width:100%;border-radius:23%}@supports(corner-shape:squircle){img{border-radius:35%;corner-shape:squircle}}</style><img alt="" src="data:image/png;base64,'+source+'">');
    await page.locator("img").evaluate(img=>img.decode());
    if (!rounded) await page.locator('img').evaluate(img=>img.style.borderRadius='0');
    return page.screenshot({omitBackground:true});
  }
  await writeFile("web/shots/badge.png",await avatar(512));
  await writeFile("web/apple-touch-icon.png",await avatar(180,{rounded:false}));
  const png = await avatar(32);
  const header = Buffer.from("00000100010020200000010020000000000016000000","hex");
  header.writeUInt32LE(png.length,14);
  await writeFile("web/favicon.ico",Buffer.concat([header,png]));
}finally{await browser.close()}
