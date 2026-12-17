import {claimPair, forgetPair, savePair} from "./pairing.js";
import {hostBridge} from "./transport.js";
import {createReceiver} from "./receiver.js";
import qr from "./qr.js";
const el = id => document.getElementById(id);
const hex = bytes => Array.from(bytes,b=>b.toString(16).padStart(2,"0")).join("");
const derive = async code => hex(new Uint8Array(await crypto.subtle.digest("SHA-256",new TextEncoder().encode(code))));

function draw(url) {
  const matrix = qr(0,"M");
  matrix.addData(url);
  matrix.make();
  const canvas = el("qr");
  const count = matrix.getModuleCount();
  const unit = 10;
  canvas.width = canvas.height = (count + 8)*unit;
  const ctx=canvas.getContext("2d");
  ctx.fillStyle = "#fff";
  ctx.fillRect(0,0,canvas.width,canvas.height);
  ctx.fillStyle = "#011c29";
  for(let y=0;y<count;y++) for(let x=0;x<count;x++){
    if(matrix.isDark(y,x))ctx.fillRect((x+4)*unit,(y+4)*unit,unit,unit);
  }
}

export function welcome(fragment,pair,saved) {
  const native = location.hostname==="127.0.0.1" && location.pathname==="/host";
  const [code,approval] = native ? fragment.split(".") : [];
  const status = el("status");
  const form=el("confirm");
  el("welcome").hidden=false;
  const mobile = matchMedia("(pointer: coarse)").matches || /Android|iPhone|iPad/.test(navigator.userAgent) || (navigator.platform==="MacIntel" && navigator.maxTouchPoints>1);
  const setup = !native && !saved && !mobile && location.pathname === "/";
  el("resources").hidden=native || !!saved;
  el("modes").hidden=native || setup;
  if (setup) {
    el("receive").hidden=true;
    el("setup").hidden=false;
    return;
  }
  if (!native) {
    el("intro").querySelector("h2").textContent="Browser audio";
    el("intro").querySelector("p").textContent="Hear your phone through this browser. Use headphones to prevent echo.";
  }
  let link, version=0, expiry, live=false, receiver;
  function release() {
    link?.close();
    receiver?.end?.();
    live=false;
    el("heading").textContent="Connection moved";
    status.textContent="Open Scubadive here to use this tab.";
    el("again").hidden=false;
    el("again").textContent="Open here";
  }
  function paired() {
    live=true;
    document.body.classList.add("connected");
    el("invite").hidden=el("modes").hidden=true;
    el("heading").textContent="Paired";
    el("again").hidden=native;
    el("again").textContent="Unpair phone";
    if(!native) claimPair(release);
  }
  function retire(message) {
    clearTimeout(expiry);
    link?.close();
    el("invite").hidden=form.hidden=true;
    status.textContent=message;
    el("again").hidden=native;
  }

  async function choose(phone) {
    const n=++version;
    clearTimeout(expiry);
    link?.close();
    receiver?.end?.();
    el("resources").hidden = native || !!saved;
    el("desktop").setAttribute("aria-pressed",String(!phone));
    el("mobile").setAttribute("aria-pressed",String(phone));
    el("receive").hidden=phone;
    el("join").hidden=!phone;
    if(phone) return;
    if(native && (!/^[0-9a-f]{20}$/.test(code)||!/^[0-9a-f]{64}$/.test(approval))) {
      return retire("Reopen Scubadive for a new pairing.");
    }
    const manual=code || hex(crypto.getRandomValues(new Uint8Array(10)));
    const secret=saved?.key || await derive(manual);
    if(n!==version) return;
    el("purpose").textContent=native?"Skydive · Mac microphone":"For Skydive, use the Mac menu QR. ";
    if(!native && !saved) {
      const setupLink=document.createElement("a");
      setupLink.href="/";
      setupLink.textContent="Mac setup";
      el("purpose").append(setupLink);
    }
    if(saved) {
      paired();
      status.textContent="Waiting for your phone…";
    } else {
      draw("https://scubadive.dev/pair#"+secret);
      status.textContent="Scan with your phone camera";
      el("manual").textContent=manual.toUpperCase().match(/.{4}/g).join(" ");
      el("manual").onclick=()=>navigator.clipboard.writeText(manual).catch(()=>{});
      el("invite").hidden=false;
      form.hidden=el("again").hidden=true;
      expiry=setTimeout(()=>retire("Code expired. Start a new session."),120000);
    }
    receiver = native ? fetch : createReceiver(secret, active => link.screen(active), !!saved);
    const deliver = async (path,options)=>{
      if(path==="/pair"){
        dispatchEvent(new Event("quiet"));
        document.body.classList.add("connected");
        clearTimeout(expiry);
        el("resources").hidden=el("invite").hidden=el("modes").hidden=true;
        el("heading").textContent="Confirm pairing";
        if(!native) status.textContent="Only approve your own phone. This browser will remember it.";
        if(native){form.hidden=false;el("digits").focus();}
      }
      const result=await receiver(path,options);
      if(path==="/pair"){
        form.hidden=true;
        el("digits").value="";
        if(result.ok) {
          if(!native) {
            const {key}=await result.clone().json();
            const stored=await savePair({key,host:true});
            if(!stored) el("purpose").textContent="Browser storage unavailable. Keep this tab open.";
          }
          paired();
        } else {
          el("heading").textContent="Pairing failed";
          if(!native) el("again").hidden=false;
          el("again").textContent="Try again";
        }
      }
      if(path==="/end" && result.ok){
        forgetPair();
        live=false;
        el("heading").textContent="Disconnected";
        el("again").textContent="New pairing";
      }
      return result;
    };
    link=hostBridge(secret,deliver,receiver.disconnect,!!saved);

    if(native){
      form.onsubmit=async event=>{
        event.preventDefault();
        const result=await fetch("/approve",{method:"POST",body:el("digits").value,headers:{Authorization:"Bearer "+approval}});
        if(!result.ok) status.textContent="Wait for the connection and try again.";
      };
      const check=setInterval(async ()=>{
        try {if((await fetch("/health")).ok) return;}catch{}
        clearInterval(check);
        retire("Session ended. Restart Scubadive.");
      },4000);
    }
  }
  window.addEventListener("pagehide",()=>link?.close(),{once:true});
  el("again").onclick=()=>{
    if(!live) return location.reload();
    forgetPair();
    receiver.end();
    link.unpair();
    live=false;
    el("heading").textContent="Phone unpaired";
    status.textContent="This phone can no longer connect.";
    el("again").textContent="New pairing";
  };
  el("desktop").onclick=()=>choose(false);
  el("mobile").onclick=()=>choose(true);
  el("join").onsubmit=async e=>{
    e.preventDefault();
    const text=el("entry").value.replace(/[\s-]/g,"").toLowerCase();
    if(!/^[a-f0-9]{20}$/.test(text)) {el("error").textContent="Enter all 20 letters and numbers.";return;}
    el("entry").value="";
    pair(await derive(text));
  };
  choose(!saved && !native && mobile);
}
