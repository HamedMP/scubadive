import { createLink } from "./rtc.js";

const paths = new Set(["/pair", "/start", "/ping", "/audio", "/mute", "/frame", "/end",
  "/skydive/open", "/skydive/stop"]);
const hex = /^[a-f0-9]{64}$/i;
const maxFrame = 2 * 1024 * 1024;
const chunk = 12000;
const disconnected = () => new Error("Laptop disconnected.");
const open = channel => channel?.readyState === "open";
const send = (channel, value) => channel.send(JSON.stringify(value));

let link, control, nextId = 0;
const pending = new Map();

function lost() {
  control = undefined;
  for (const job of pending.values()) job.finish(null, disconnected());
  window.dispatchEvent(new Event("scubadive-lost"));
}

function response(data) {
  if (typeof data !== "string" || data.length > 1024) return;
  const { id, status, session, screen, unpaired, skydive } = JSON.parse(data);
  if (unpaired === true && id === undefined) {
    window.dispatchEvent(new Event("scubadive-unpaired"));
    return;
  }
  if (typeof screen === "boolean" && id === undefined) {
    window.dispatchEvent(new CustomEvent("scubadive-screen", { detail: screen }));
    return;
  }
  const job = pending.get(id);
  if (!job || !Number.isInteger(status) || status < 200 || status > 599) return;
  if (job.path === "/pair" && status === 200) {
    if (!hex.test(session?.key)) return;
    link.rotate(session.key);
    job.finish(Response.json(session));
  } else {
    const headers = job.path === "/ping" && status === 204 && skydive === true
      ? { "x-scubadive-skydive": "on" } : {};
    job.finish(new Response(null, { status, headers }));
  }
}

// Each ordered binary packet starts with the request ID and total JPEG
// length, both uint32 big endian. Discard late frames after cancellation.
function picture(data) {
  if (!(data instanceof ArrayBuffer) || data.byteLength <= 8 || data.byteLength > chunk + 8) return;
  const header = new DataView(data);
  const job = pending.get(header.getUint32(0));
  const size = header.getUint32(4);
  if (job?.path !== "/frame" || !size || size > maxFrame) return;
  job.image ??= new Uint8Array(size);
  const bytes = new Uint8Array(data, 8);
  if (job.image.length !== size || job.offset + bytes.length > size) return;
  job.image.set(bytes, job.offset);
  job.offset += bytes.length;
  if (job.offset === size) {
    job.finish(new Response(job.image, { headers: { "Content-Type": "image/jpeg" } }));
  }
}

const restored = () => window.dispatchEvent(new Event("scubadive-restored"));

function phoneLink(secret, ready) {
  link = createLink({
    host: false, secret, onClose: lost,
    onOpen(channel, pictures) {
      control = channel;
      pictures.binaryType = "arraybuffer";
      pictures.onmessage = event => {
        if (control === channel) picture(event.data);
      };
      channel.onmessage = event => {
        if (control !== channel) return;
        try { response(event.data); } catch { link.retry(); }
      };
      ready();
    },
  });
}

export function restorePhone(key) {
  if (location.hostname === "scubadive.dev") phoneLink(key, restored);
}

export function closePhone() {
  link?.close();
  link = undefined;
}

export async function request(path, options) {
  if (globalThis.location?.hostname !== "scubadive.dev") return fetch(path, options);
  const { method, signal, body } = options;
  signal?.throwIfAborted();
  const headers = new Headers(options.headers);
  const key = headers.get("Authorization")?.match(/^Bearer ([0-9a-f]{64})$/i)?.[1];
  if (!paths.has(path) || method !== "POST" || !key) throw new Error("Invalid request.");
  if (path !== "/pair" && !open(control)) throw disconnected();
  const id = ++nextId;
  const message = {
    id, path, key, code: headers.get("X-Code"),
    turn: Number(headers.get("X-Turn")), seq: Number(headers.get("X-Seq")),
    audio: body ? btoa(String.fromCharCode(...new Uint8Array(body))) : undefined,
  };

  return new Promise((resolve, reject) => {
    const timeout = path === "/pair" ? 90000 : path === "/ping" ? 3200 : 10000;
    const timer = setTimeout(cancel, timeout);
    function finish(value, error) {
      if (!pending.delete(id)) return;
      clearTimeout(timer);
      signal?.removeEventListener("abort", cancel);
      if (error) reject(error);
      else resolve(value);
      if (path === "/end" || (path === "/pair" && !value?.ok)) link?.close();
    }
    function cancel() {
      finish(null, signal?.reason || new DOMException("Request timed out", "TimeoutError"));
      if (path === "/ping" && control) link.retry();
    }
    pending.set(id, { path, finish, offset: 0 });
    signal?.addEventListener("abort", cancel, { once: true });
    try {
      if (path === "/pair") {
        phoneLink(key, () => {
          if (pending.has(id)) send(control, message);
          else restored();
        });
      } else {
        if (path === "/audio" && control.bufferedAmount > 16000) throw disconnected();
        send(control, message);
      }
    } catch (error) {
      finish(null, error);
    }
  });
}

// Never forward a remote URL, method, or unfiltered header to localhost.
function localOptions({ path, key, code, turn, seq, audio }) {
  if (!paths.has(path) || typeof key !== "string" || !hex.test(key)) throw Error();
  const headers = { Authorization: "Bearer " + key };
  const options = { method: "POST", redirect: "error", credentials: "omit", headers };
  if (path === "/pair") {
    if (typeof code !== "string" || !/^\d{6}$/.test(code)) throw Error();
    headers["X-Code"] = code;
  }
  if (path === "/audio" || path === "/mute" || path === "/start") {
    if (!Number.isSafeInteger(turn) || turn < 1) throw Error();
    headers["X-Turn"] = String(turn);
  }
  if (path === "/audio") {
    if (!Number.isSafeInteger(seq) || seq < 1 || typeof audio !== "string" || audio.length !== 5120) throw Error();
    headers["X-Seq"] = String(seq);
    options.body = Uint8Array.from(atob(audio), c => c.charCodeAt(0));
    if (options.body.length !== 3840) throw Error();
  }
  return options;
}

function sendFrame(channel, id, image) {
  if (!image.length || image.length > maxFrame || channel.bufferedAmount > 64000) throw Error();
  for (let offset = 0; offset < image.length; offset += chunk) {
    const bytes = image.subarray(offset, offset + chunk);
    const packet = new Uint8Array(bytes.length + 8);
    const header = new DataView(packet.buffer);
    header.setUint32(0, id);
    header.setUint32(4, image.length);
    packet.set(bytes, 8);
    channel.send(packet);
  }
}

export function hostBridge(secret, deliver = fetch, onDisconnect, paired = false) {
  const status = document.getElementById("status");
  let current, ended = false, lastTurn = 0, watchdog, lastScreen;
  let count = 0, reset = 0;
  // A suspended mobile tab can leave a half-open connection behind.
  // Free the transport for a new handshake without retiring the key.
  function watch() {
    clearTimeout(watchdog);
    watchdog = setTimeout(() => bridge.retry(), 22000);
  }
  const bridge = createLink({
    host: true, secret,
    onClose() {
      clearTimeout(watchdog);
      current = undefined;
      onDisconnect?.();
      if (ended) return bridge.close();
      status.textContent = "Waiting for your phone…";
      if (paired && lastTurn) {
        deliver("/mute", localOptions({ path: "/mute", key: secret, turn: lastTurn })).catch(() => {});
      }
    },
    onOpen(channel, pictures) {
      current = channel;
      if (paired) {
        watch();
        if (lastScreen !== undefined) send(channel, { screen: lastScreen });
      }
      status.textContent = paired ? "Phone connected" : "Enter the six digits on your phone.";
      const busy = new Set();
      channel.onmessage = async ({ data }) => {
        if (ended || current !== channel || typeof data !== "string" || data.length > 6000) return;
        const now = performance.now();
        if (now >= reset) { count = 0; reset = now + 1000; }
        if (++count > 40) return;
        let msg, options;
        try {
          msg = JSON.parse(data);
          options = localOptions(msg);
        } catch { return; }
        const { path, id, key, turn } = msg;
        if (!Number.isInteger(id) || id < 1 || id > 0xffffffff || key !== secret) return;
        if (path === "/pair" ? paired : !paired) return;
        if (busy.has(id) || (busy.size >= 8 && path !== "/mute" && path !== "/end")) return;
        if (paired) watch();
        if (path === "/start") lastTurn = Math.max(lastTurn, turn);
        busy.add(id);
        try {
          const result = await deliver(path, options);
          if (current !== channel || ended) return;
          let session;
          if (path === "/pair" && !result.ok) status.textContent = "Pairing failed. Start a new session.";
          if (path === "/pair" && result.ok) {
            session = await result.json();
            if (current !== channel || !hex.test(session.key)) return;
            lastScreen ??= session.screen;
            session.screen = lastScreen;
            paired = true;
            watch();
            secret = session.key;
            bridge.rotate(secret);
            status.textContent = "Phone connected";
          }
          if (path === "/frame" && result.ok) {
            const image = new Uint8Array(await result.arrayBuffer());
            if (current === channel && !ended) sendFrame(pictures, id, image);
          } else {
            const skydive = path === "/ping" && result.status === 204
              ? result.headers.get("x-scubadive-skydive") === "on" : undefined;
            send(channel, { id, status: result.status, session, skydive });
          }
          if (path === "/end" && result.ok) {
            ended = true;
            clearTimeout(watchdog);
            status.textContent = "Session ended";
          }
        } catch {
          if (current === channel && open(channel)) send(channel, { id, status: 503 });
        } finally {
          busy.delete(id);
        }
      };
    },
  });
  return {
    close: bridge.close,
    unpair() {
      ended = true;
      try {
        if (open(current)) send(current, { unpaired: true });
      } finally {
        bridge.close();
      }
    },
    screen(active) {
      lastScreen = active;
      if (paired && !ended && open(current)) send(current, { screen: active });
    },
  };
}
