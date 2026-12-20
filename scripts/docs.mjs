import {copyFile, mkdir, readFile, readdir, writeFile} from "node:fs/promises";
import MarkdownIt from "markdown-it";
import {build} from "esbuild";

// Add Markdown files to docs/pages and list them in reading order here.
const sections = {
  "Getting started": {index:"Overview", installation:"Install on Mac", pairing:"Pair your phone", permissions:"Permissions"},
  "Using Scubadive": {audio:"Audio & inputs", skydive:"Use with Skydive", screen:"Screen sharing"},
  "Scubadive Live": {live:"Desktop Live", canvas:"Canvas", "phone-live":"iPhone Live"},
  "Help": {troubleshooting:"Troubleshooting", privacy:"Privacy & safety"},
};
const md = new MarkdownIt({html:false});
const esc = md.utils.escapeHtml;
const url = id => id === "index" ? "/docs" : "/docs/"+id;
const origin = "https://scubadive.dev";
const pages = Object.entries(sections).flatMap(([group, entries]) =>
  Object.entries(entries).map(([id,label]) => ({id, label, group, path:url(id)})));

// Render a standalone screenshot's Markdown title as its visible caption.
async function screenshot(tokens, i) {
  const image = tokens[i].children[0];
  const src = image.attrGet("src"), caption = image.attrGet("title");
  if (!/^\/shots\/[a-z-]+\.png$/.test(src) || !image.content.trim() || !caption)
    throw Error("Use a local screenshot, descriptive alt text and a caption for "+src);
  const png = await readFile("web"+src);
  tokens[i-1].tag = tokens[i+1].tag = "figure";
  image.type = "screenshot";
  image.meta = {width:png.readUInt32BE(16),height:png.readUInt32BE(20),src,caption};
}

md.renderer.rules.screenshot = (tokens,i) => {
  const {width,height,src,caption} = tokens[i].meta;
  return `<a href="${esc(src)}"><img src="${esc(src)}" width="${width}" height="${height}" loading="lazy" alt="${esc(tokens[i].content)}"></a><figcaption>${esc(caption)}</figcaption>`;
};

async function article(page) {
  const source = await readFile("docs/pages/"+page.id+".md","utf8");
  const tokens = md.parse(source,{});
  const headings = [], links = [], ids = new Set();
  for (const [i, token] of tokens.entries()) {
    if (token.type === "heading_open" && token.tag !== "h1") {
      const label = tokens[i+1].content;
      const base = label.toLowerCase().replace(/[^\p{L}\p{N}]+/gu,"-").replace(/^-|-$/g,"") || "section";
      let id = base;
      for(let j=2;ids.has(id);j++) id = base+"-"+j;
      ids.add(id);
      token.attrSet("id",id);
      if (token.tag === "h2") headings.push({label,id});
    }
    if (token.children?.length===1 && token.children[0].type==="image" &&
        tokens[i-1]?.type==="paragraph_open") await screenshot(tokens,i);
    for (const child of token.children ?? []) {
      if (child.type === "link_open") links.push(child.attrGet("href"));
    }
  }
  if(tokens[0]?.tag !== "h1" || tokens.filter(t=>t.type==="heading_open" && t.tag==="h1").length !== 1 ||
     tokens[3]?.type !== "paragraph_open") throw Error("Use one title and an intro in "+page.id);
  const title = tokens[1].content;
  const intro = tokens[4].children.map(t=>t.content).join("");
  const html = md.renderer.render(tokens.slice(6),md.options,{});
  const lead = md.renderer.render(tokens.slice(3,6),md.options,{});
  const text = tokens.flatMap(t=>t.children?.map(c=>c.content) ?? []).join(" ").replace(/\s+/g," ");
  return {...page, title, source, intro, headings, html, lead, text, links, ids};
}
function template(page,i,list) {
  const {path,group,title,intro,headings,lead,html}=page;
  const nav = Object.entries(sections).map(([category, entries])=>
    `<h2>${esc(category)}</h2>`+Object.entries(entries).map(([id,label])=>
      `<a href="${url(id)}"${id===page.id?' aria-current="page"':""}>${esc(label)}</a>`).join("")).join("");
  const toc = headings.map(h=>`<a href="#${h.id}">${esc(h.label)}</a>`).join("");
  const pager = (item,next)=>item?`<a href="${item.path}" rel="${next?"next":"prev"}"><small>${next?"Next →":"← Previous"}</small>${esc(item.label)}</a>`:"";
  return `<!doctype html>
<html lang="en"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>${esc(title)} · Scubadive Docs</title>
<meta name="description" content="${esc(intro)}">
<link rel="canonical" href="${origin+path}">
<meta property="og:title" content="${esc(title)} · Scubadive Docs">
<meta property="og:description" content="${esc(intro)}">
<meta property="og:image" content="${origin}/scubadive-live.jpg">
<link rel="alternate" type="text/markdown" href="${path}.md">
<link rel="apple-touch-icon" sizes="180x180" href="/apple-touch-icon.png">
  <link rel="icon" href="/favicon.svg"><link rel="stylesheet" href="/docs/guide.css">
<script type="module" src="/docs/guide.js"></script>
</head><body>
<a class="skip" href="#main">Skip to content</a>
<header><div class="top">
  <button id="menu" aria-label="Toggle navigation" aria-expanded="false" aria-controls="sidebar">☰</button>
  <a class="brand" href="/"><img src="/favicon.svg" width="32" height="32" alt="">Scubadive</a><a href="/docs" class="home">Docs</a>
  <button id="search" aria-label="Search docs"><span class="lens"></span><span>Search docs</span><kbd>⌘ K</kbd></button>
  <a class="pair" href="/pair">Pair a phone ↗</a>
</div></header>
<div class="layout">
  <nav id="sidebar" aria-label="Documentation">${nav}</nav>
  <main id="main">
    <div class="meta"><span>${esc(group)}</span><button id="copy" aria-live="polite">Copy page</button></div>
    <article>
      <h1>${esc(title)}</h1><div class="lead">${lead}</div>
      ${i===0?'<div class="banner"><img src="/shots/badge.png" width="512" height="512" alt=""></div>':""}
      ${toc?'<details><summary>On this page</summary>'+toc+'</details>':""}
      ${html}
    </article>
    <nav class="pager" aria-label="Adjacent articles">${pager(list[i-1],false)}${pager(list[i+1],true)}</nav>
    <footer><a href="${path}.md">View Markdown</a><a href="https://github.com/HamedMP/scubadive">GitHub</a><a href="/support">Support</a></footer>
  </main>
  <aside>${toc?"<h2>On this page</h2>"+toc:""}</aside>
</div>
<dialog aria-label="Search the documentation"><div class="searchbar"><input type="search" placeholder="Search the docs" aria-label="Search the docs" autofocus><button id="close">Close</button></div><div id="results" aria-live="polite"></div></dialog>
</body></html>`;
}

export async function buildDocs(root) {
  const dir=root+"/docs";
  await mkdir(dir,{recursive:true});
  const all=await Promise.all(pages.map(article));
  for (const file of await readdir("docs/pages")) {
    if(file.endsWith(".md") && !pages.some(p=>p.id+".md"===file)) throw Error("Missing docs navigation entry for "+file);
  }
  for(const [i,page] of all.entries()){
    for (const href of page.links) {
      const link = new URL(href,origin+page.path);
      if(link.origin!==origin || !/^\/docs(\/|$)/.test(link.pathname)) continue;
      const dest=all.find(p=>p.path===link.pathname);
      if(!dest || (link.hash && !dest.ids.has(decodeURIComponent(link.hash.slice(1))))) throw Error(page.path+" has broken link "+href);
    }
    await writeFile(root+page.path+".html",template(page,i,all));
    await writeFile(root+page.path+".md",page.source);
  }
  await writeFile(dir+"/search.json",JSON.stringify(all.map(({title,path,group,text})=>({title,path,group,text}))));
  await writeFile(root+"/llms.txt","# Scubadive\n\n"+all.map(p=>`- [${p.title}](${origin}${p.path}.md)`).join("\n")+"\n");
  await writeFile(root+"/sitemap.xml",`<?xml version="1.0" encoding="UTF-8"?><urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">${["",...all.map(p=>p.path)].map(path=>"<url><loc>"+origin+path+"</loc></url>").join("")}</urlset>`);
  for (const asset of ["instrument-sans.woff2","instrument-sans-OFL.txt"]) await copyFile("docs/"+asset,dir+"/"+asset);
  await build({entryPoints:["web/docs/guide.ts","web/docs/guide.css"],outdir:dir,bundle:true,minify:true,format:"esm",external:["/docs/*","/caustics.svg","/Bricolage.woff2"]});
}
