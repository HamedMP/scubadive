type Page = {path:string; title:string; group:string; text:string};
const dialog = document.querySelector("dialog")!;
const input = dialog.querySelector("input")!;
const results = document.querySelector<HTMLElement>("#results")!;
const menu = document.querySelector<HTMLButtonElement>("#menu")!;
const copy = document.querySelector<HTMLButtonElement>("#copy")!;
let pages: Page[] | undefined;
let loading = false;

function toggleNav(show:boolean) {
  document.body.classList.toggle("open", show);
  menu.setAttribute("aria-expanded", String(show));
}
menu.onclick = () => toggleNav(!document.body.classList.contains("open"));
document.querySelector("main")!.addEventListener("click", () => toggleNav(false));
const normalize = (s:string) => s.normalize("NFKC").toLowerCase().replaceAll("’","'");
function render() {
  if (!pages) return;
  const terms = normalize(input.value).trim().split(/\s+/).filter(Boolean);
  const hits = pages.flatMap(page => {
    const title = normalize(page.title);
    const text = normalize(page.text);
    const positions = terms.map(term => text.indexOf(term));
    if (positions.includes(-1)) return [];
    const score = terms.reduce((sum,t)=>sum+(title.includes(t)?10:1),0);
    return [{page, score, start:Math.max(0,(positions[0] ?? 0)-40)}];
  }).sort((a,b)=>b.score-a.score);
  results.replaceChildren();
  if (!hits.length) results.textContent = "No matches. Try “microphone” or “pair”.";
  for (const {page,start} of hits) {
    const link=document.createElement("a");
    link.href=page.path;
    const label=document.createElement("strong");
    label.textContent=page.title;
    const snippet=document.createElement("small");
    snippet.textContent=(start?"…":"")+page.text.slice(start,start+135)+"…";
    link.append(label,snippet);
    results.append(link);
  }
  results.scrollTop=0;
}
async function search() {
  toggleNav(false);
  if (!dialog.open) dialog.showModal();
  input.select();
  if (loading) return;
  if (!pages) {
    loading = true;
    results.textContent="Loading guides…";
    try {
      const response=await fetch("/docs/search.json");
      if (!response.ok) throw Error();
      pages=await response.json();
    } catch { results.textContent="Search unavailable. Browse the guides from the menu."; return; }
    finally { loading = false; }
  }
  render();
}
document.querySelector("#search")!.addEventListener("click",search);
document.querySelector("#close")!.addEventListener("click",()=>dialog.close());
input.addEventListener("input",render);
document.addEventListener("keydown",event=>{
  if ((event.metaKey||event.ctrlKey)&&event.key.toLowerCase()==="k") {
    event.preventDefault();
    void search();
  }
  if (event.key==="Escape") toggleNav(false);
  if (!dialog.open) return;
  if (event.key==="Enter" && event.target===input) results.querySelector("a")?.click();
  if (event.key==="ArrowDown"||event.key==="ArrowUp") {
    event.preventDefault();
    const links=[input,...Array.from(results.querySelectorAll("a"))];
    const current=links.findIndex(el=>el===document.activeElement);
    links[(current+(event.key==="ArrowUp"?-1:1)+links.length)%links.length].focus();
  }
});
if (!/Mac|iPhone|iPad/.test(navigator.platform)) document.querySelector("kbd")!.textContent="Ctrl K";
let copyAttempt = 0;
let resetCopy: number | undefined;
copy.onclick=async()=>{
  const attempt = ++copyAttempt;
  window.clearTimeout(resetCopy);
  try {
    const res=await fetch(document.querySelector<HTMLLinkElement>('link[type="text/markdown"]')!.href);
    if (!res.ok) throw Error();
    const text = await res.text();
    if (attempt !== copyAttempt) return;
    await navigator.clipboard.writeText(text);
    if (attempt !== copyAttempt) return;
    copy.textContent="Copied";
  } catch {
    if (attempt !== copyAttempt) return;
    const selection=window.getSelection();
    selection?.selectAllChildren(document.querySelector("article")!);
    copy.textContent="Select Copy";
  }
  resetCopy = window.setTimeout(()=>copy.textContent="Copy page",2000);
};
const headings=Array.from(document.querySelectorAll("article h2"));
const toc=Array.from(document.querySelectorAll("aside a"));
function track() {
  const index=headings.reduce((n,h,i)=>h.getBoundingClientRect().top<=135?i:n,0);
  toc.forEach((a,i)=>a.classList.toggle("active",i===index));
}
window.addEventListener("scroll",track,{passive:true});
track();
