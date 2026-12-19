import { liveRelay, type NativeControl } from "./live.ts";
import { createLink } from "./rtc.ts";
import { readRequest, readReply, readSession, type RequestMessage, type Command, type Reply, type LiveOffer } from "./protocol.ts";

interface Pending {
  path: Command["path"];
  finish: (value: Response | null, error?: unknown) => void;
  offset: number;
  image?: Uint8Array<ArrayBuffer>;
}
type Delivery = (path: Command["path"], options: RequestInit) => Promise<Response>;

const maxFrame = 2 * 1024 * 1024;
const chunk = 12000;
const disconnected = () => new Error("Laptop disconnected.");
const open = (channel?: RTCDataChannel): channel is RTCDataChannel => channel?.readyState === "open";
const send = (channel: RTCDataChannel, value: RequestMessage | Reply) => channel.send(JSON.stringify(value));

let link: ReturnType<typeof createLink> | undefined;
let control: RTCDataChannel | undefined;
let nextId = 0;
const pending = new Map<number, Pending>();

function lost() {
  control = undefined;
  for (const job of pending.values()) job.finish(null, disconnected());
  window.dispatchEvent(new Event("scubadive-lost"));
}

function response(data: unknown) {
  if (typeof data !== "string" || data.length > 1024) return;
  const reply = readReply(JSON.parse(data));
  if ("unpaired" in reply) {
    window.dispatchEvent(new Event("scubadive-unpaired"));
    return;
  }
  if ("screen" in reply) {
    window.dispatchEvent(new CustomEvent("scubadive-screen", { detail: reply.screen }));
    return;
  }
  const { id, status, session, skydive, input, voiceTools } = reply;
  const job = pending.get(id);
  if (!job) return;
  if (job.path === "/pair" && status === 200) {
    if (!session || !link) return;
    link.rotate(session.key);
    job.finish(Response.json(session));
  } else {
    const headers: Record<string, string> = job.path === "/ping" && status === 204 && skydive === true
      ? { "x-scubadive-skydive": "on" } : {};
    if (job.path === "/ping" && status === 204 && voiceTools) headers["x-scubadive-voice-tools"] = "on";
    if (job.path === "/ping" && status === 204 && input) headers["x-scubadive-input"] = "on";
    job.finish(new Response(null, { status, headers }));
  }
}

// Each ordered binary packet starts with the request ID and total JPEG
// length, both uint32 big endian. Discard late frames after cancellation.
function picture(data: unknown) {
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

function phoneLink(secret: string, ready: () => void) {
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
        try { response(event.data); } catch { link?.retry(); }
      };
      ready();
    },
  });
}

export function restorePhone(key: string) {
  if (location.hostname === "scubadive.dev") phoneLink(key, restored);
}

export function closePhone() {
  link?.close();
  link = undefined;
}

export async function request(path: Command["path"], options: RequestInit & { body?: ArrayBuffer }): Promise<Response> {
  if (globalThis.location?.hostname !== "scubadive.dev") return fetch(path, options);
  const { method, signal, body } = options;
  signal?.throwIfAborted();
  const headers = new Headers(options.headers);
  const key = headers.get("Authorization")?.match(/^Bearer ([0-9a-f]{64})$/i)?.[1];
  if (method !== "POST" || !key) throw new Error("Invalid request.");
  if (path !== "/pair" && !open(control)) throw disconnected();
  const id = nextId = (nextId % 0xffffffff) + 1;
  const message = readRequest({
    id, path, key, code: headers.get("X-Code"),
    turn: Number(headers.get("X-Turn")), seq: Number(headers.get("X-Seq")),
    audio: body ? btoa(String.fromCharCode(...new Uint8Array(body))) : undefined,
  });

  return new Promise<Response>((resolve, reject) => {
    const timeout = path === "/pair" ? 90000 : path === "/ping" ? 3200 : 10000;
    const timer = setTimeout(cancel, timeout);
    function finish(value: Response | null, error?: unknown) {
      if (!pending.delete(id)) return;
      clearTimeout(timer);
      signal?.removeEventListener("abort", cancel);
      if (!value) reject(error);
      else resolve(value);
      if (path === "/end" || (path === "/pair" && !value?.ok)) link?.close();
    }
    function cancel() {
      finish(null, signal?.reason || new DOMException("Request timed out", "TimeoutError"));
      if (path === "/ping" && control) link?.retry();
    }
    pending.set(id, { path, finish, offset: 0 });
    signal?.addEventListener("abort", cancel, { once: true });
    try {
      if (path === "/pair") {
        phoneLink(key, () => {
          if (pending.has(id) && open(control)) send(control, message);
          else restored();
        });
      } else {
        if (!open(control) || (path === "/audio" && control.bufferedAmount > 16000)) throw disconnected();
        send(control, message);
      }
    } catch (error) {
      finish(null, error);
    }
  });
}

// Never forward a remote URL, method, or unfiltered header to localhost.
function localOptions(message: Command & { key: string }): RequestInit {
  const headers: Record<string, string> = { Authorization: "Bearer " + message.key };
  const options: RequestInit = { method: "POST", redirect: "error", credentials: "omit", headers };
  if (message.path === "/pair") headers["X-Code"] = message.code;
  if ("turn" in message) headers["X-Turn"] = String(message.turn);
  if (message.path === "/audio") {
    headers["X-Seq"] = String(message.seq);
    options.body = Uint8Array.from(atob(message.audio), c => c.charCodeAt(0));
  }
  return options;
}

function sendFrame(channel: RTCDataChannel, id: number, image: Uint8Array) {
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

export function hostBridge(secret: string, deliver: Delivery = fetch, onDisconnect?: () => void, paired = false,
  authorizeLive?: (offer: LiveOffer) => Promise<string>, controlLive?: NativeControl) {
  const status = document.getElementById("status")!;
  let current: RTCDataChannel | undefined;
  let ended = false, lastTurn = 0;
  let watchdog: number | undefined, lastScreen: boolean | undefined;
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
      const busy = new Set<number>();
      const live = liveRelay(() => current === channel && !ended && open(channel),
        message => send(channel, message), (id, data) => {
          if (pictures.bufferedAmount > 64000) return false;
          sendFrame(pictures, id, data);
          return true;
        }, authorizeLive, controlLive);
      channel.onmessage = async ({ data }) => {
        if (ended || current !== channel || typeof data !== "string" || data.length > 25600) return;
        const now = performance.now();
        if (now >= reset) { count = 0; reset = now + 1000; }
        if (++count > 40) return;
        let msg, options;
        try {
          msg = readRequest(JSON.parse(data));
          options = localOptions(msg);
        } catch { return; }
        const { path, id, key } = msg;
        if (key !== secret) return;
        if (path === "/pair" ? paired : !paired) return;
        if (busy.has(id) || (busy.size >= 8 && path !== "/mute" && path !== "/disconnect" && path !== "/end" && path !== "/live/end")) return;
        if (paired) watch();
        if (path === "/start" || path === "/test-start" || path === "/skydive/mute" || path === "/disconnect") lastTurn = Math.max(lastTurn, msg.turn);
        busy.add(id);
        try {
          if (authorizeLive && (path === "/disconnect" || path === "/end")) {
            // Fence this channel before awaiting HTTP, including an offer
            // already awaiting a native reply. A reconnect uses a new channel.
            live.close();
            onDisconnect?.();
          }
          if (msg.path === "/live" || msg.path === "/live/review" || msg.path === "/live/preview" ||
              msg.path === "/live/workspace" || msg.path === "/live/frame" || msg.path === "/live/decision" || msg.path === "/live/end") {
            await live.handle(msg);
            return;
          }
          const result = await deliver(path, options);
          if (current !== channel || ended) return;
          let session;
          if (path === "/pair" && !result.ok) status.textContent = "Pairing failed. Start a new session.";
          if (path === "/pair" && result.ok) {
            session = readSession(await result.json());
            if (current !== channel || ended) return;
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
            const input = skydive && result.headers.get("x-scubadive-input") === "on";
            const voiceTools = path === "/ping" && result.status === 204
              && result.headers.get("x-scubadive-voice-tools") === "on";
            send(channel, { id, status: result.status, session, skydive, input, voiceTools });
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
    screen(active: boolean) {
      lastScreen = active;
      if (paired && !ended && open(current)) send(current, { screen: active });
    },
  };
}
