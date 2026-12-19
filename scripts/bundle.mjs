import {build} from "esbuild";
import {writeFile} from "node:fs/promises";
// Rust embeds this module directly so Mac builds can stay independent of Node.
await build({
  entryPoints: ["web/transport/index.ts"], outfile: "web/transport.js",
  format: "esm", target: "es2022", bundle: true, minify: true,
  banner: { js: "// Generated from web/transport/*.ts by pnpm build. Edit the TypeScript sources." },
});
await build({entryPoints:["node_modules/qrcode-generator/dist/qrcode.mjs"],outfile:"web/qr.js",format:"esm",minify:true,banner:{js:"/*! "+await readFile("scripts/qr-license.txt","utf8")+"*/"}});
// Wrap a vector mask rasterized at 32px in a standard Windows icon directory.
import {deflateSync, crc32} from "node:zlib";
const u32=n=>{const b=Buffer.alloc(4);b.writeUInt32BE(n);return b};
const block=(tag,data)=>{const bytes=Buffer.concat([Buffer.from(tag),data]);return Buffer.concat([u32(data.length),bytes,u32(crc32(bytes))])};
const rows=[];
for(let y=0;y<32;y++){
  rows.push(0);
  for(let x=0;x<32;x++){
    const dx=Math.abs(x-15.5),dy=y-15.5;
    const dist=Math.hypot(Math.max(0,dx-6),Math.max(0,Math.abs(dy)-1));
    const mask=Math.min(dist-6,Math.max(dx-4,dy-3))<=0 && dist<7 && (dist>=4.5||dy>=Math.min(5,2+dx*.7)||Math.hypot(dx-6,dy+2)<1.5);
    rows.push(...(mask?[144,255,233]:[0,48,72]),Math.hypot(Math.max(0,dx-8),Math.max(0,Math.abs(dy)-8))>8?0:255);
  }
}
const png=Buffer.concat([Buffer.from("89504e470d0a1a0a","hex"),block("IHDR",Buffer.from([0,0,0,32,0,0,0,32,8,6,0,0,0])),block("IDAT",deflateSync(Buffer.from(rows))),block("IEND",Buffer.alloc(0))]);
const header=Buffer.from("00000100010020200000010020000000000016000000","hex");
header.writeUInt32LE(png.length,14);
await writeFile("web/favicon.ico",Buffer.concat([header,png]));

// Publish one matching set of hashed scripts and styles per deployment.
import {mkdir,readFile,copyFile,rm} from "node:fs/promises";
import {basename} from "node:path";
const outdir="target/worker-assets";
await rm(outdir,{recursive:true,force:true});
await mkdir(outdir,{recursive:true});
const {metafile}=await build({
  splitting:true,
  external:["/surface.jpg","/instrument-sans.woff2","/waterline.svg","/waterline-edge.svg"],
  entryPoints:["app.js","reef.js","ocean.js","style.css","home.css"].map(name=>"web/"+name),
  outdir,entryNames:"[name]-[hash]",bundle:true,format:"esm",minify:true,metafile:true,
  legalComments:"inline"
});
const site=await readFile("web/home.html","utf8");
let html=(await readFile("web/index.html","utf8"))
  .replace("<!-- Browser homepage -->",site)
  .replace("</head>",'  <link rel="stylesheet" href="/home.css">\n</head>');
for(const [file,info] of Object.entries(metafile.outputs)){
  if(info.entryPoint) html=html.replaceAll("/"+basename(info.entryPoint),"/"+basename(file));
}
await writeFile(outdir+"/index.html",html);
for(const file of ["_headers","_redirects","privacy.html","support.html","help.css","worklet.js","favicon.ico","favicon.svg","underwater-v1.jpg","scubadive-live.jpg","surface.jpg","waterline.svg","waterline-edge.svg"]){
  await copyFile("web/"+file,outdir+"/"+file);
}

for(const font of ["instrument-sans.woff2","instrument-sans-OFL.txt"]) {
  await copyFile("docs/"+font,outdir+"/"+font);
}
await mkdir(outdir+"/shots");
for (const name of ["badge", "live", "phone", "settings", "guide", "history", "canvas", "scan", "muted", "annotated-fish", "spot-the-fish"]) {
  await copyFile("web/shots/"+name+".png", outdir+"/shots/"+name+".png");
}

import {buildDocs} from "./docs.mjs";
await buildDocs(outdir);
