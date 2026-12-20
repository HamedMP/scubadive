import "./water.js";
import { welcome } from "./welcome.js";
import { claimPair, savePair, savedPair, forgetPair, isDisconnected, setDisconnected } from "./pairing.js";
import { request, restorePhone, closePhone } from "./transport.js";
import { createMic, setKey, commandTurn, disconnectTurn } from "./mic.js";

const el = id => document.getElementById(id);
const toggle = el("toggle");
const end = el("end");
const connection = el("connection");
let held;
let closing = false;
const skydive = el("skydive");
const actions = el("skydiveDialog");
const actionMessage = el("skydiveMessage");
let action;
const meter = el("meter");
const bars = Array.from({ length: 31 }, (_, i) => {
  const bar = document.createElementNS("http://www.w3.org/2000/svg", "rect");
  bar.setAttribute("x", i * 8);
  bar.setAttribute("rx", 2);
  bar.setAttribute("width", 4);
  bar.setAttribute("fill", "currentColor");
  meter.append(bar);
  return bar;
});
const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
const levels = bars.map(() => 0);
function onLevel(fraction) {
  levels.shift();
  levels.push(Math.min(1, Math.sqrt(fraction)));
  bars.forEach((bar, i) => {
    const height = reducedMotion.matches ? 4 : 4 + Math.round(46 * levels[i]);
    bar.setAttribute("y", (52 - height) / 2);
    bar.setAttribute("height", height);
  });
}

let key;
let heartbeat;
let checking;
let stored = true;
let state;
let attempt = 0;
const mic = createMic({ onLevel, onError: message => mute(message) });

function show(next, title, hint) {
  state = next;
  el("hint").classList.remove("important");
  document.body.dataset.state = next;
  toggle.disabled = !key || !!action;
  skydive.disabled = !key || next === "reconnecting";
  if (skydive.disabled) actions.close();
  connection.hidden = !key && !held;
  connection.textContent = held ? "Reconnect" : "Disconnect";
  connection.disabled = closing;
  end.disabled = closing || (!key && !held && next !== "offline");
  el("endLabel").textContent = key || held ? "Unpair" : "Back to pairing";
  toggle.setAttribute("aria-pressed", String(next === "live"));
  toggle.setAttribute("aria-label", next === "live" ? "Mute microphone"
    : next === "starting" ? "Cancel microphone" : "Unmute microphone");
  el("title").textContent = title;
  el("hint").textContent = hint;
  if (next !== "live") {
    levels.fill(0);
    onLevel(0);
  }
}

let testTimer;
function mute(message) {
  clearTimeout(testTimer);
  mic.stop();
  if (key) {
    show("muted", "Mic muted", message || "Tap the mic to speak through your laptop.");
    if (message) el("hint").classList.add("important");
  }
}

toggle.addEventListener("click", () => toggleMic());
async function toggleMic(test = false) {
  if (!key || document.hidden || action) return;
  if (state !== "muted") return mute();
  const current = ++attempt;
  show("starting", "Starting mic…", "Allow microphone access if prompted.");
  try {
    await mic.start(test);
    if (current !== attempt || state !== "starting") return;
    if (test) {
      show("live", "Recording test", "Speak for 5 seconds. Play the recording on your Mac.");
      testTimer = setTimeout(() => {
        if (current === attempt && state === "live") mute("Choose Play recording in the Mac menu.");
      }, 5000);
    } else show("live", "Mic is live", "Sending audio to your laptop. Tap the mic to mute.");
  } catch (error) {
    if (current !== attempt || state !== "starting") return;
    mute(error.name === "NotAllowedError"
      ? "Allow microphone access in browser settings, then tap the mic."
      : error.message || "Couldn’t open the microphone. Tap to retry.");
  }
}

async function post(path, credential, code, turn) {
  const controller = new AbortController();
  const timeout = setTimeout(() => controller.abort(), code ? 90000 : path.startsWith("/skydive/") ? 10000 : 3500);
  const headers = { Authorization: "Bearer " + credential };
  if (turn) headers["X-Turn"] = String(turn);
  if (code) headers["X-Code"] = code;
  try {
    return await request(path, {
      method: "POST",
      headers,
      signal: controller.signal,
      redirect: "error",
      keepalive: path === "/end" || path === "/disconnect",
    });
  } finally {
    clearTimeout(timeout);
  }
}

let inputAvailable = false;
let voiceTools = false;
let appControl = false;
function showActions(message = "", confirming = false) {
  el("skydiveTitle").textContent = confirming ? "Stop Skydive?" : appControl ? "Skydive" : "Options";
  actionMessage.textContent = message;
  el("openSkydive").hidden = el("stopSkydive").hidden = confirming || !appControl;
  el("muteSkydive").hidden = confirming || !voiceTools || !appControl;
  el("unmuteSkydive").hidden = el("muteSkydive").hidden || state !== "muted";
  el("testVoice").hidden = confirming || !voiceTools || state !== "muted";
  el("muteSkydive").disabled = el("unmuteSkydive").disabled = el("testVoice").disabled = !!action;
  el("openSkydive").disabled = el("stopSkydive").disabled = !!action;
  el("inputChoices").hidden = confirming || !inputAvailable;
  el("macInput").disabled = el("phoneInput").disabled = !!action;
  el("confirmStop").hidden = !confirming;
  el("closeSkydive").textContent = confirming ? "Cancel" : "Close";
}

skydive.onclick = () => {
  showActions(action?.message || (state === "live" ? "Your phone mic is on." : ""));
  actions.showModal();
};
el("closeSkydive").onclick = () => actions.close();
el("stopSkydive").onclick = () => {
  showActions("This can interrupt work on your Mac. Your phone mic will turn off.", true);
  el("closeSkydive").focus();
};
el("testVoice").onclick = () => {
  if (state !== "muted" || !voiceTools || action) return;
  actions.close();
  void toggleMic(true);
};
el("muteSkydive").onclick = () => runAction("mute");
el("unmuteSkydive").onclick = () => {
  if (state !== "muted" || !appControl || action) return;
  actions.close();
  void toggleMic();
};
el("macInput").onclick = () => runAction("input-mac");
el("phoneInput").onclick = () => runAction("input-phone");
el("openSkydive").onclick = () => runAction("open");
el("confirmStop").onclick = () => {
  if (!el("confirmStop").hidden) void runAction("stop");
};
async function runAction(command) {
  if (!actions.open || skydive.hidden || skydive.disabled || action || document.hidden || !key) return;
  if (!appControl || (command === "mute" && !voiceTools)) return;
  const opening = command === "open";
  const switching = command.startsWith("input-");
  if (switching && !inputAvailable) return;
  const current = action = { message: command === "mute" ? "Muting Skydive…" : switching ? "Switching Mac input…" : opening ? "Opening Skydive…" : "Stopping Skydive…" };
  // Cancel even an in-progress permission request. Only the mic button can
  // start a new turn, regardless of how the Mac responds to this command.
  attempt++;
  mute();
  showActions(current.message);
  let status;
  try {
    status = (await post("/skydive/" + command, key, undefined, command === "mute" ? commandTurn() : undefined)).status;
  } catch {
    // Keep the pairing. A timeout does not tell us what happened on the Mac.
  }
  if (current !== action) return;
  action = undefined;
  toggle.disabled = !key || state === "reconnecting";
  if (actions.open) {
    if (command === "mute") {
      showActions(status === 204 ? "Skydive muted." : "Phone muted. Couldn’t confirm Skydive is muted.");
      return;
    }
    if (switching) {
      const device = command === "input-mac" ? "Built-in microphone" : "Phone input";
      showActions(status === 204 ? device + " selected. Your phone mic is off."
        : status === 423 ? "Resume phone audio in the Mac menu first."
        : "Couldn’t switch inputs. Check the Mac menu and make sure Skydive is muted.");
      return;
    }
    showActions(status === 204
      ? (opening ? "Open requested. Your phone mic is off." : "Quit requested. Your phone mic is off.")
      : "Couldn’t confirm the request. Check your Mac. Your phone mic is off.");
  }
}

function disconnect(title, hint, ending = false) {
  action = undefined;
  clearTimeout(testTimer);
  appControl = voiceTools = inputAvailable = false;
  skydive.hidden = true;
  stopView();
  el("screenHint").hidden = true;
  el("viewer").hidden = true;
  clearInterval(heartbeat);
  checking = undefined;
  attempt++;
  mic.stop({ ending });
  key = undefined;
  setKey(undefined);
  document.body.classList.remove("online");
  el("link").textContent = "Offline";
  show("offline", title, hint);
}

function showDisconnected(session, persisted) {
  held = session;
  disconnect("Disconnected", persisted
    ? "Still paired. Reconnect when you’re ready."
    : "Still paired in this tab. Your browser couldn’t save this preference.");
  show("disconnected", el("title").textContent, el("hint").textContent);
}

connection.onclick = async () => {
  if (closing) return;
  if (held) {
    const session = held;
    held = undefined;
    setDisconnected(false);
    return connected(session, true);
  }
  if (!key) return;
  const previous = key, turn = disconnectTurn();
  closing = true;
  showDisconnected({ key, screen: false }, setDisconnected(true));
  try {
    // Mute is sent independently for older hosts that lack /disconnect.
    await post("/disconnect", previous, undefined, turn);
  } catch { /* Local capture has already stopped even if the host is offline. */ }
  finally {
    closePhone();
    closing = false;
    connection.disabled = end.disabled = false;
  }
};

function unpaired() {
  held = undefined;
  forgetPair();
  disconnect("Unpaired", "Scan a new QR code to connect again.", true);
  closePhone();
}
window.addEventListener("scubadive-unpaired", unpaired);
end.addEventListener("click", async () => {
  if (held) {
    held = undefined;
    forgetPair();
    disconnect("Unpaired here", "Remove this phone on your laptop too.");
    return;
  }
  if (!key) return location.reload();
  const previous = key;
  forgetPair();
  disconnect("Unpaired", "Removing this device from your laptop…", true);
  try {
    const response = await post("/end", previous);
    if (!response.ok) throw new Error();
    el("hint").textContent = "Scan a new QR code to connect again.";
  } catch {
    el("hint").textContent = "Removed here. If your laptop is offline, unpair there too.";
  } finally {
    closePhone();
  }
});

async function ping() {
  // The host serializes audio setup with pings. A slow Skydive launch
  // has its own deadline and must not trip the shorter ping timeout.
  if (!key || checking || state === "starting" || action) return;
  const check = checking = {};
  try {
    const response = await post("/ping", key);
    if (!key || checking !== check) return;
    if (response.status === 401 || response.status === 403) {
      return unpaired();
    }
    if (response.status !== 204) throw new Error();
    appControl = response.headers.get("x-scubadive-skydive") === "on";
    voiceTools = response.headers.get("x-scubadive-voice-tools") === "on";
    inputAvailable = appControl && response.headers.get("x-scubadive-input") === "on";
    skydive.hidden = !appControl && !voiceTools;
    el("actionLabel").textContent = appControl ? "Skydive" : "Options";
    if (skydive.hidden) actions.close();
    else if (actions.open && el("confirmStop").hidden) showActions(actionMessage.textContent);
    // Direct HTTPS has no WebRTC control channel for menu changes.
    const sharing = response.headers.get("x-scubadive-screen");
    if (sharing === "on" || sharing === "off") {
      viewer.hidden = sharing === "off";
      if (viewer.hidden && viewing) stopView();
    }
    if (state === "reconnecting") {
      document.body.classList.add("online");
      el("link").textContent = "Connected";
      mute();
    }
  } catch {
    if (!key || checking !== check) return;
    stopView();
    mic.stop();
    document.body.classList.remove("online");
    el("link").textContent = "Offline";
    show("reconnecting", "Reconnecting…", "Still paired. Keep Scubadive open on your laptop. Your mic is off.");
    toggle.disabled = true;
  } finally {
    if (checking === check) checking = undefined;
  }
}

function pause() {
  actions.close();
  checking = undefined;
  stopView();
  if (state === "live" || state === "starting") mute();
}
function resume() {
  if (!key || document.hidden || checking) return;
  if (state === "muted") {
    document.body.classList.remove("online");
    el("link").textContent = "Checking";
    show("reconnecting", "Checking connection…", "Your mic will stay muted until you tap it.");
    toggle.disabled = true;
  }
  void ping();
}
document.addEventListener("visibilitychange", () => {
  if (document.hidden) pause();
  else resume();
});
window.addEventListener("pagehide", () => {
  pause();
  if (stored) closePhone();
});
window.addEventListener("pageshow", event => {
  if (event.persisted && stored) location.reload();
});
window.addEventListener("online", resume);
window.addEventListener("pageshow", resume);
window.addEventListener("scubadive-restored", resume);
window.addEventListener("scubadive-lost", () => {
  if (!key) return;
  checking = undefined;
  stopView();
  mic.stop();
  document.body.classList.remove("online");
  el("link").textContent = "Offline";
  show("reconnecting", "Reconnecting…", "Your mic is off until you tap it again.");
  toggle.disabled = true;
});

function pairingCode() {
  const word = new Uint32Array(1);
  // Reject the incomplete final range to keep all six-digit values equally likely.
  do crypto.getRandomValues(word);
  while (word[0] >= Math.floor(2 ** 32 / 1000000) * 1000000);
  return String(word[0] % 1000000).padStart(6, "0");
}

function showPhone() {
  dispatchEvent(new Event("quiet"));
  el("welcome").hidden = true;
  el("session").hidden = false;
  el("link").hidden = false;
  document.body.classList.remove("landing");
  history.replaceState(null, "", location.pathname);
}

function connected(session, restoring, stayOffline = false) {
  claimPair(() => {
    held = undefined;
    disconnect("Connection moved", "Open Scubadive again to use this tab.");
    closePhone();
  });
  if (stayOffline) return showDisconnected(session, true);
  key = session.key;
  appControl = session.skydive === true;
  skydive.hidden = !appControl;
  setKey(key, Date.now());
  el("viewer").hidden = restoring || !session.screen;
  el("screenHint").hidden = !session.canShare;
  if (restoring) {
    show("reconnecting", "Reconnecting…", "Still paired. Open Scubadive on your laptop. Your mic stays off.");
    toggle.disabled = true;
    restorePhone(key);
    if (location.hostname !== "scubadive.dev") void ping();
  } else {
    document.body.classList.add("online");
    el("link").textContent = "Connected";
    mute(stored ? undefined : "Storage unavailable. Keep this tab open to stay paired.");
  }
  if (!restoring) void ping();
  heartbeat = setInterval(ping, 4000);
}

async function pair(token) {
  showPhone();
  if (!/^[0-9a-f]{64}$/i.test(token)) {
    return disconnect("Pair your phone", "Scan the QR code on your laptop to connect.");
  }
  try {
    el("code").textContent = pairingCode();
    show("approval", "Pair your phone", "When your laptop asks, enter these digits within a minute. This browser will remember your laptop.");
    const response = await post("/pair", token, el("code").textContent);
    if (!response.ok) throw new Error();
    const session = await response.json();
    if (!session.key) throw new Error();
    stored = await savePair({key: session.key, screen: !!session.screen, canShare: !!session.canShare});
    connected(session, false);
  } catch {
    disconnect("Couldn’t pair", "Check the code or try a different network. A VPN can block direct connections.");
  } finally {
    el("code").textContent = "";
  }
}

let viewing;
let browserShare = false;
const viewer = el("viewer");
const viewport = el("viewport");
const display = el("display");
const paint = display.getContext("2d");
const view = el("view");
const expand = el("expand");
const viewMic = el("viewMic");
window.addEventListener("scubadive-screen", ({ detail }) => {
  if (!key) return;
  browserShare = detail;
  if (!detail) stopView();
  viewer.hidden = !detail;
  el("screenHint").hidden = detail;
});
window.addEventListener("scubadive-lost", () => {
  if (browserShare) {
    viewer.hidden = true;
    el("screenHint").hidden = !key;
  }
  browserShare = false;
});

// All gestures operate on the local canvas, never on the desktop.
let zoom = 1, panX = 0, panY = 0;
const fingers = new Map();
const clamp = (n, limit) => Math.min(limit, Math.max(-limit, n));
function transform(scale, x, y) {
  zoom = Math.max(1, Math.min(8, scale));
  const w = viewport.clientWidth, h = viewport.clientHeight;
  const fit = Math.min(w / display.width, h / display.height) * zoom;
  panX = clamp(x, Math.max(0, (display.width * fit - w) / 2));
  panY = clamp(y, Math.max(0, (display.height * fit - h) / 2));
  display.style.transform = "translate(" + panX + "px," + panY + "px) scale(" + zoom + ")";
  viewport.classList.toggle("zoomed", zoom > 1);
  el("resetZoom").textContent = Math.round(zoom * 100) + "%";
  el("smaller").disabled = zoom === 1;
  el("larger").disabled = zoom === 8;
}
function zoomAt(scale, before, after = before) {
  const box = viewport.getBoundingClientRect();
  const x = before.x - box.left - box.width / 2;
  const y = before.y - box.top - box.height / 2;
  const ratio = Math.max(1, Math.min(8, scale)) / zoom;
  transform(scale, x + after.x - before.x - (x - panX) * ratio,
    y + after.y - before.y - (y - panY) * ratio);
}
function centerZoom(factor) {
  const scale = Math.max(1, Math.min(8, zoom * factor));
  transform(scale, panX * scale / zoom, panY * scale / zoom);
}
el("resetZoom").onclick = () => transform(1, 0, 0);
el("smaller").onclick = () => centerZoom(1 / 1.5);
el("larger").onclick = () => centerZoom(1.5);
new ResizeObserver(() => {
  if (!viewport.hidden) transform(zoom, panX, panY);
}).observe(viewport);
function gesture() {
  const [a, b = a] = fingers.values();
  return { x: (a.x+b.x)/2, y: (a.y+b.y)/2, distance: Math.max(1, Math.hypot(a.x-b.x, a.y-b.y)) };
}
let tap, lastTap;
viewport.onpointerdown = event => {
  if (event.button !== 0 || fingers.size >= 2) return;
  viewport.setPointerCapture(event.pointerId);
  fingers.set(event.pointerId, event);
  tap = fingers.size === 1 ? event : undefined;
  if (!tap) lastTap = undefined;
};
viewport.onpointermove = event => {
  if (!fingers.has(event.pointerId)) return;
  if (tap && Math.hypot(event.x - tap.x, event.y - tap.y) > 8) tap = undefined;
  const before = gesture();
  fingers.set(event.pointerId, event);
  const after = gesture();
  zoomAt(zoom * after.distance / before.distance, before, after);
};
viewport.onpointerup = event => {
  if (!fingers.delete(event.pointerId) || !tap || event.timeStamp - tap.timeStamp > 350) return;
  if (lastTap && event.timeStamp - lastTap.timeStamp < 350 &&
      Math.hypot(event.x - lastTap.x, event.y - lastTap.y) < 30) {
    zoomAt(zoom > 1 ? 1 : 2.5, event);
    lastTap = undefined;
  } else lastTap = event;
  tap = undefined;
};
viewport.onlostpointercapture = event => {
  if (fingers.delete(event.pointerId)) tap = lastTap = undefined;
};
viewport.addEventListener("wheel", event => {
  if (!event.ctrlKey && !event.metaKey && zoom === 1) return;
  event.preventDefault();
  zoomAt(zoom * Math.exp(-event.deltaY * 0.006), event);
}, { passive: false });
viewport.onkeydown = event => {
  const move = { ArrowLeft: [40,0], ArrowRight: [-40,0], ArrowUp: [0,40], ArrowDown: [0,-40] }[event.key];
  if (move) transform(zoom, panX + move[0], panY + move[1]);
  else if (event.key === "+" || event.key === "=") centerZoom(1.5);
  else if (event.key === "-") centerZoom(1 / 1.5);
  else if (event.key === "0") transform(1, 0, 0);
  else return;
  event.preventDefault();
};

// Keep mute reachable even when the browser promotes only the viewer.
viewMic.onclick = () => toggle.click();
new MutationObserver(() => {
  viewMic.disabled = toggle.disabled;
  viewMic.setAttribute("aria-label", toggle.getAttribute("aria-label"));
  viewMic.setAttribute("aria-pressed", toggle.getAttribute("aria-pressed"));
}).observe(toggle, { attributes: true });
function expanded(active) {
  viewer.classList.toggle("expanded", active);
  expand.setAttribute("aria-pressed", String(active));
  expand.setAttribute("aria-label", active ? "Exit full screen" : "Full screen");
  if (!active && document.fullscreenElement === viewer) document.exitFullscreen().catch(() => {});
}
expand.onclick = async () => {
  if (viewer.classList.contains("expanded")) return expanded(false);
  expanded(true);
  try {
    await viewer.requestFullscreen?.();
    if (!viewer.classList.contains("expanded")) expanded(false);
  } catch { /* iPhone and denied requests keep the viewport-filling CSS layout. */ }
};
document.addEventListener("fullscreenchange", () => {
  if (document.fullscreenElement !== viewer) expanded(false);
});
document.addEventListener("keydown", event => {
  if (event.key === "Escape" && viewer.classList.contains("expanded")) expanded(false);
});

function stopView(label = "View screen") {
  viewing?.abort();
  viewing = undefined;
  expanded(false);
  viewport.hidden = true;
  fingers.clear();
  tap = lastTap = undefined;
  transform(1, 0, 0);
  paint.clearRect(0, 0, display.width, display.height);
  view.textContent = label;
  document.body.classList.remove("viewing");
}
async function renderFrame(blob, controller) {
  // Decode offscreen. The previous frame survives retries and remains visible
  // until the new pixels are ready to paint in the same rendering task.
  const image = new Image();
  const url = URL.createObjectURL(blob);
  try {
    image.src = url;
    await image.decode();
    if (controller !== viewing) return;
    if (image.naturalWidth * image.naturalHeight > 9000000) throw new Error("Frame too large");
    const resized = display.width !== image.naturalWidth || display.height !== image.naturalHeight;
    if (resized) {
      display.width = image.naturalWidth;
      display.height = image.naturalHeight;
    }
    paint.drawImage(image, 0, 0);
    if (viewport.hidden || resized) {
      viewport.hidden = false;
      document.body.classList.add("viewing");
      transform(zoom, panX, panY);
    }
  } finally {
    URL.revokeObjectURL(url);
  }
}
view.addEventListener("click", async () => {
  if (viewing) return stopView();
  if (!key || document.hidden || !document.body.classList.contains("online")) return;
  const controller = viewing = new AbortController();
  view.textContent = "Hide screen";
  let failures = 0;
  while (controller === viewing) {
    const start = performance.now();
    try {
      const response = await request("/frame", {
        method: "POST", redirect: "error", signal: controller.signal,
        headers: { Authorization: "Bearer " + key }
      });
      if (controller !== viewing) return;
      if ([401,403,410].includes(response.status)) return stopView();
      if (!response.ok) throw Error();
      await renderFrame(await response.blob(), controller);
      failures = 0;
    } catch {
      if (controller !== viewing) return;
      if (++failures > 3) return stopView("Screen unavailable · retry");
    }
    const interval = failures ? 250 * failures : state === "live" ? 350 : 170;
    await new Promise(resolve => setTimeout(resolve, Math.max(0, interval - (performance.now() - start))));
  }
});

const fragment=location.hash.slice(1);
const explore = location.pathname === "/" && location.search === "?explore" && el("homepage");
history.replaceState(null, "", location.pathname + (explore ? "?explore" : ""));
async function boot() {
  if (/^[0-9a-f]{64}$/i.test(fragment)) return pair(fragment);
  const localHost = location.hostname === "127.0.0.1" && location.pathname === "/host";
  if (explore) {
    return welcome(fragment || "explore", pair, null);
  }
  const localSite = location.hostname === "127.0.0.1" && location.pathname === "/" && el("homepage");
  const saved = !localHost && await savedPair();
  if (saved && !saved.host) {
    showPhone();
    connected(saved, true, isDisconnected());
  } else if (location.hostname === "scubadive.dev" || localHost || localSite) {
    welcome(fragment, pair, saved);
  } else {
    void pair(fragment);
  }
}
void boot();
