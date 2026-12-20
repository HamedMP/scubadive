// Rebuild the link cards and README banner from the same artwork as the app.
import {chromium} from "playwright-core";
import {readFile} from "node:fs/promises";
const browser=await chromium.launch({executablePath:process.env.CHROMIUM});
try {
  const page=await browser.newPage({reducedMotion:"reduce"});
  const data=async (path,type)=>"data:"+type+";base64,"+await readFile(path,"base64");
  const waves=await data("web/caustics.svg","image/svg+xml");
  const ocean=await data("mac/Menu/Ocean.jpg","image/jpeg");
  const font=await data("web/Bricolage.woff2","font/woff2");
  const badge=await data("web/shots/badge.png","image/png");
  for (const [path,width,height,subtitle] of [
    ["web/scubadive-live.jpg",1200,630,"Control your Mac by voice or text."],
    ["web/underwater-v1.jpg",1200,630,"Your phone as a wireless microphone."],
    ["docs/hero.jpg",1500,520,"Talk to your Mac. From your desk or your phone."],
  ]) {
    await page.setViewportSize({width,height});
    await page.setContent(`<!doctype html><style>
      @font-face{font-family:Bricolage;src:url(${font});font-weight:200 800}
      body{margin:0;color:#0b2545;background:linear-gradient(#84ceff,#46adf7);height:100vh;
        display:grid;place-content:center;font:550 42px/1.1 Bricolage;text-align:center}
      body::before,body::after{content:"";position:absolute;inset:0;z-index:-1}
      body::before{background:url(${waves}) center/920px;opacity:.65}
      body::after{top:55%;background:linear-gradient(#46adf797,#1d8acf66),url(${ocean}) center 14% / cover;
        mask-image:linear-gradient(transparent,black 90%)}
      h1{font-size:clamp(124px,12vw,162px);font-weight:800;letter-spacing:-.075em;display:flex;
        align-items:center;justify-content:center;gap:26px;margin:0 0 24px}
      img{width:1.04em;filter:drop-shadow(0 10px 15px #062e573d)}
      p{letter-spacing:-.04em;margin:0 auto 34px;border-radius:60px;background:white;padding:16px 36px}
    </style><h1><img alt="" src="${badge}">scubadive</h1><p>${subtitle}</p>`);
    await page.evaluate(()=>document.fonts.ready);
    await page.screenshot({path,quality:94});
  }
} finally { await browser.close(); }
