import {claimPair, forgetPair, savePair, setDisconnected, isDisconnected} from "./pairing.js";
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
  const mobile = matchMedia("(pointer: coarse)").matches || /Android|iPhone|iPad/.test(navigator.userAgent) || (navigator.platform==="MacIntel" && navigator.maxTouchPoints>1);
  if (!native && !saved && location.pathname === "/" && (!mobile || location.search === "?explore") && el("homepage")) {
    document.body.classList.add("site");
    document.body.append(el("homepage").content);
    document.querySelector("header").hidden = true;
    const tools = document.querySelector("#site .sound");
    tools.append(el("water"), el("motion"));
    const mark = document.querySelector("header svg");
    for (const brand of document.querySelectorAll("#site .brand")) brand.prepend(mark.cloneNode(true));
    void import("./home.ts").then(({openSite}) => openSite(fragment)).catch(() => {
      // Keep reading, download and pairing available if a deploy replaced this chunk.
      document.querySelector("#surface canvas").hidden = true;
      for (const info of document.querySelectorAll(".choices [hidden]")) info.hidden = false;
      for (const button of document.querySelectorAll(".choices button")) {
        button.setAttribute("aria-expanded", "true");
        button.disabled = true;
      }
    });
    return;
  }
  el("welcome").hidden=false;
  el("resources").hidden=native || !!saved;
  el("modes").hidden=native;
  if (!native) {
    el("intro").querySelector("h2").textContent="Browser audio";
    el("intro").querySelector("p").textContent="Hear your phone through this browser. Use headphones to prevent echo.";
  }
  const connection = el("hostConnection");
  let offline = !!saved && isDisconnected();
  let link, version=0, expiry, live=false, receiver;
  function release() {
    link?.close();
    receiver?.end?.();
    live=false;
    connection.hidden=true;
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
    connection.hidden=native;
    if(!native) claimPair(release);
  }
  function showOffline(persisted) {
    el("heading").textContent="Disconnected";
    connection.textContent="Reconnect";
    status.textContent=persisted ? "Your phone stays paired. Reconnect here to allow access." :
      "Still paired in this tab. Your browser couldn’t save this preference.";
  }
  connection.onclick=()=>{
    if(!live || native) return;
    offline=!offline;
    const persisted=setDisconnected(offline);
    if(offline) {
      link?.close();
      receiver?.end();
      return showOffline(persisted);
    }
    connection.textContent="Disconnect";
    choose(false);
    el("resumeAudio").click();
  };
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
      if(offline) return showOffline(true);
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
            saved={key,host:true};
            const stored=await savePair(saved);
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
        connection.hidden=true;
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
    receiver?.end();
    link?.unpair();
    connection.hidden=true;
    live=false;
    el("heading").textContent="Phone unpaired";
    status.textContent="This phone can no longer connect.";
    el("again").textContent="New pairing";
  };
  el("desktop").onclick=()=>choose(false);
  el("mobile").onclick=()=>choose(true);
  if(!native) setupScanner(pair);
  el("join").onsubmit=async e=>{
    e.preventDefault();
    const value = el("entry").value.trim();
    if(privateLink(value)) {el("entry").value=""; return openPrivate(value);}
    const text=el("entry").value.replace(/[\s-]/g,"").toLowerCase();
    if(!/^[a-f0-9]{20}$/.test(text)) {el("error").textContent="Enter all 20 letters and numbers.";return;}
    el("entry").value="";
    pair(await derive(text));
  };
  choose(!saved && !native && mobile);
}
// Camera frames never leave this page. Only the hosted pairing form starts
// the scanner, so direct HTTPS hosts need neither camera access nor a decoder.
function setupScanner(pair) {
  const dialog = el("camera"), video = el("preview"), hint = el("scanHint");
  const canvas = document.createElement("canvas");
  const ctx = canvas.getContext("2d", { willReadFrequently:true });
  let active;
  function stop() {
    if (!active) return;
    clearTimeout(active.timer);
    active.stream?.getTracks().forEach(track => track.stop());
    active = undefined;
    video.srcObject = null;
    dialog.close();
  }
  dialog.oncancel = stop;
  el("stopCamera").onclick = stop;
  window.addEventListener("pagehide", stop);
  document.addEventListener("visibilitychange", () => { if (document.hidden) stop(); });
  el("scan").onclick = async () => {
    if (active) return;
    const run = active = {};
    el("error").textContent = "";
    hint.textContent = "Allow camera access to scan. Images stay on this device.";
    dialog.showModal();
    try {
      const stream = await navigator.mediaDevices.getUserMedia({
        video: { facingMode: {ideal:"environment"}, width:{ideal:1280} }, audio:false,
      });
      if (run !== active) {
        stream.getTracks().forEach(track => track.stop());
        return;
      }
      run.stream = stream;
      video.srcObject = stream;
      const [{default:decode}] = await Promise.all([import("jsqr"), video.play()]);
      if (run !== active) return;
      hint.textContent = "Center the QR code in the frame.";
      const scan = () => {
        if (run !== active) return;
        if (stream.getVideoTracks()[0]?.readyState !== "live") {
          stop();
          el("error").textContent = "Camera stopped. Scan again or enter the code.";
          return;
        }
        if (video.readyState >= 2 && video.videoWidth && video.videoHeight) {
          const side = Math.min(video.videoWidth, video.videoHeight);
          const size = Math.min(640, side);
          if (canvas.width !== size) canvas.width = canvas.height = size;
          ctx.drawImage(video,(video.videoWidth-side)/2,(video.videoHeight-side)/2,side,side,0,0,size,size);
          const result = decode(ctx.getImageData(0,0,size,size).data,size,size,{inversionAttempts:"dontInvert"});
          if (result) {
            const match = /^https:\/\/scubadive\.dev\/pair#([a-f0-9]{64})$/.exec(result.data);
            if (match) {
              stop();
              void pair(match[1]);
              return;
            }
            if (privateLink(result.data)) {
              stop();
              openPrivate(result.data);
              return;
            }
            hint.textContent = "Use a Scubadive QR from your own laptop.";
          }
        }
        run.timer = setTimeout(scan,150);
      };
      scan();
    } catch {
      if (run !== active) return;
      stop();
      el("error").textContent = "Couldn’t open the camera. Allow camera access or enter the code instead.";
    }
  };
}

const privateLink = value => /^https:\/\/[a-z0-9.-]+\.ts\.net:8443\/?#[a-f0-9]{64}$/i.test(value);
function openPrivate(value) {
  const host = new URL(value).hostname;
  if (confirm("Connect to " + host + " over Tailscale? Only continue if this is your own Mac.")) {
    location.assign(value);
  }
}
