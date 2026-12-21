import {build} from "esbuild";
import {writeFile} from "node:fs/promises";
// Rust embeds this module directly so Mac builds can stay independent of Node.
await build({
  entryPoints: ["web/transport/index.ts"], outfile: "web/transport.js",
  format: "esm", target: "es2022", bundle: true, minify: true,
  banner: { js: "// Generated from web/transport/*.ts by pnpm build. Edit the TypeScript sources." },
});
await build({entryPoints:["node_modules/qrcode-generator/dist/qrcode.mjs"],outfile:"web/qr.js",format:"esm",minify:true,banner:{js:"/*! "+await readFile("scripts/qr-license.txt","utf8")+"*/"}});
// Publish one matching set of hashed scripts and styles per deployment.
import {mkdir,readFile,copyFile,cp,rm} from "node:fs/promises";
import {basename} from "node:path";
const outdir="target/worker-assets";
await rm(outdir,{recursive:true,force:true});
await mkdir(outdir,{recursive:true});
const {metafile}=await build({
  splitting:true,
  external:["/art/*","/Bricolage.woff2","/caustics.svg","/tail.svg","/dive-sea.jpg","/surface.jpg","/instrument-sans.woff2","/waterline.svg","/waterline-edge.svg"],
  entryPoints:["home.ts","style.css","home.css"].map(name=>"web/"+name),
  outdir,entryNames:"[name]-[hash]",bundle:true,format:"esm",minify:true,metafile:true,
  legalComments:"inline"
});
const site=await readFile("web/home.html","utf8");
let html=(await readFile("web/index.html","utf8"))
  .replace("<!-- Browser homepage -->",site)
  .replace('./app.js', '/home.ts')
  .replace('./style.css', '/style.css')
  .replace(/  <script type="module" src="\/(ocean|reef)\.js"><\/script>\n/g, '')
  .replace("</head>",'  <link id="site-style" rel="stylesheet" href="/home.css" media="not all">\n</head>');
for(const [file,info] of Object.entries(metafile.outputs)){
  if(info.entryPoint) html=html.replaceAll("/"+basename(info.entryPoint),"/"+basename(file));
}
await cp("web/art",outdir+"/art",{recursive:true});
await writeFile(outdir+"/index.html",html);
for(const file of ["Bricolage.woff2","caustics.svg","tail.svg","cursor.svg","_headers","_redirects","privacy.html","support.html","help.css","worklet.js","favicon.ico","favicon.svg","apple-touch-icon.png","underwater-v1.jpg","scubadive-live.jpg","surface.jpg","waterline.svg","waterline-edge.svg"]){
  await copyFile("web/"+file,outdir+"/"+file);
}

await copyFile("mac/Menu/Ocean.jpg",outdir+"/dive-sea.jpg");
await copyFile("brand/OFL.txt",outdir+"/Bricolage-OFL.txt");
for(const font of ["instrument-sans.woff2","instrument-sans-OFL.txt"]) {
  await copyFile("docs/"+font,outdir+"/"+font);
}
await mkdir(outdir+"/shots");
for (const name of ["badge", "mac-bubble", "live", "phone", "settings", "guide", "history", "canvas", "scan", "muted", "meetings", "annotated-fish", "spot-the-fish"]) {
  await copyFile("web/shots/"+name+".png", outdir+"/shots/"+name+".png");
}

import {buildDocs} from "./docs.mjs";
await buildDocs(outdir);
