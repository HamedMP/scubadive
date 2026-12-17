import {chromium} from "playwright-core";
import {existsSync} from "node:fs";
import assert from "node:assert/strict";
const cached=process.env.HOME+"/.cache/ms-playwright/chromium_headless_shell-1255/chrome-headless-shell-linux64/chrome-headless-shell";
const browser=await chromium.launch({executablePath:existsSync(cached)?cached:undefined});
try{
  const p=await browser.newPage({isMobile:true,hasTouch:true,viewport:{width:393,height:852}});
  await p.goto("https://scubadive.dev/pair");
  await p.waitForSelector("#entry");
  for(const [width,height,top,bottom,side] of [[393,852,60,34,0],[852,393,0,21,59]]){
    await p.setViewportSize({width,height});
    const result=await p.evaluate(([top,bottom,side])=>{
      const root=document.documentElement;
      for(const [edge,val] of Object.entries({top,bottom,left:side,right:side}))root.style.setProperty("--safe-"+edge,val+"px");
      const bounds=id=>document.querySelector(id).getBoundingClientRect();
      return [getComputedStyle(root).backgroundColor,bounds("#ocean").top,bounds("#ocean").bottom,bounds("h1").top,bounds("h1").left,bounds("#motion").right,document.body.scrollWidth]
    },[top,bottom,side]);
    assert.equal(result[0],"rgb(0, 57, 72)");
    assert.ok(result[1]<=0 && result[2]>=height && result[3]>=top && result[4]>=side && result[5]<=width-side && result[6]<=width);
    console.log("Simulated insets passed",width,height);
  }
}finally{await browser.close()}
