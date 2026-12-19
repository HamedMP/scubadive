// Run from the repository root with pnpm exec node scripts/hero.mjs.
// Use the real phone UI, local assets, and synthetic levels. The browser
// never opens a microphone, initiates a connection, or reads a saved pair.
import { chromium } from "playwright-core";
import { mkdir, readFile } from "node:fs/promises";

const browser = await chromium.launch({
  executablePath: process.env.CHROMIUM,
  args: ["--enable-unsafe-swiftshader"],
});

try {
  const phone = await browser.newPage({
    viewport: { width: 390, height: 675 },
    deviceScaleFactor: 2, isMobile: true, hasTouch: true,
  });
  const fixtures = {
    "/transport.js": `export async function request(path) {
        if (path === "/ping") return new Response(null, {status:204});
        throw Error("Offline preview");
      }
      export function restorePhone(){} export function closePhone(){}`,
    "/welcome.js": "export function welcome(){}",
    "/pairing.js": `export function claimPair(){} export function savePair(){}
      export function savedPair(){} export function forgetPair(){}
      export function isDisconnected(){return false} export function setDisconnected(){}`,
    "/mic.js": `export function setKey(){}
      export function commandTurn(){} export function disconnectTurn(){}
      export function createMic({onLevel}) {
        return {stop(){},start(){
          const levels = [2,3,7,10,5,12,23,17,8,4,8,16,30,39,27,17,6,9,20,28,21,11,4,7,15,19,10,6,3,1,1];
          for (const n of levels) onLevel((n/46)**2);
        }};
      }`,
    "/app.js": (await readFile("web/app.js", "utf8")).split("const fragment=")[0] +
      '\nshowPhone(); connected({ key: "preview" }, false); clearInterval(heartbeat);',
  };
  phone.on("pageerror", error => console.error(error.message));
  await phone.route("**/*", route => {
    const path = new URL(route.request().url()).pathname;
    if (Object.hasOwn(fixtures, path)) {
      return route.fulfill({ contentType: "text/javascript", body: fixtures[path] });
    }
    const file = path === "/" ? "/index.html" : path;
    if (!/^\/[\w.-]+\.(js|html|css|svg)$/.test(file)) return route.abort();
    return route.fulfill({ path: "web" + file });
  });
  await phone.goto("https://scubadive.invalid/");
  await phone.locator("#toggle").click({ timeout: 5000 });
  await phone.waitForSelector('body[data-state="live"]', { timeout: 5000 });
  await phone.evaluate(() => {
    document.body.classList.add("paused");
    window.dispatchEvent(new Event("resize"));
  });
  const badge = await readFile("web/shots/badge.png", "base64");
  await phone.locator("h1 img").evaluate(img => img.decode());
  const screen = (await phone.screenshot({ animations: "disabled" })).toString("base64");
  await phone.close();

  const font = (await readFile("docs/instrument-sans.woff2")).toString("base64");
  const page = await browser.newPage({ viewport: { width: 1500, height: 520 }, reducedMotion: "reduce" });
  await page.setContent(`<!doctype html><style>
    @font-face {font-family:Instrument;src:url(data:font/woff2;base64,${font});font-weight:400 700}
    body {margin:0;overflow:hidden;background:#00243a;font-family:Instrument,Arial,sans-serif;color:white}
    canvas,main {position:absolute;inset:0;width:100%;height:100%}
    #ocean {height:600px}
    main {display:flex;flex-direction:column;justify-content:center;box-sizing:border-box;padding:40px 0 0 100px;
      background:linear-gradient(90deg,#001c3482,transparent 71%),linear-gradient(transparent 27%,#001f342e 58%,#00102366)}
    h1 {display:flex;align-items:center;font-size:119px;letter-spacing:-.021em;line-height:1;font-weight:700;
      gap:26px;margin:0;text-shadow:0 6px 29px #00172844}
    h1 img {width:140px;margin-top:8px}
    p {font-size:41px;letter-spacing:-.032em;font-weight:450;margin:22px 0 0 7px;color:#d1f5ff}
    figure {position:absolute;top:38px;right:172px;width:345px;padding:4px;margin:0;border-radius:52px;
      transform:rotate(8deg);background:linear-gradient(120deg,#a4bcc4,#f6ffff 9%,#344957 32%,#66818a 68%,#afc7d5);
      box-shadow:0 0 0 1px #002f37,1px 5px 0 #314755,-22px 27px 60px #000b1966}
    figure img {display:block;box-sizing:border-box;width:100%;border:10px solid #05090b;border-radius:49px}
  </style><body class="paused">
    <canvas id="ocean"></canvas><canvas id="reef"></canvas><button hidden id="motion"></button>
    <main><h1><img alt="" src="data:image/png;base64,${badge}">Scubadive</h1><p>Your phone as a wireless microphone</p></main>
    <figure><img alt="" src="data:image/png;base64,${screen}"></figure>`);
  for (const path of ["web/ocean.js", "web/reef.js"]) {
    await page.addScriptTag({ path, type: "module" });
  }
  await page.evaluate(async () => {
    await Promise.all([document.fonts.ready, ...Array.from(document.images, img=>img.decode())]);
    if (!document.querySelector("#ocean").getContext("webgl")) throw Error("WebGL required");
  });
  await mkdir("docs", { recursive: true });
  await page.screenshot({ path: "docs/hero.jpg", quality: 95 });
} finally {
  await browser.close();
}
