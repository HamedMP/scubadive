const utf8 = new TextEncoder();
const random = size => crypto.getRandomValues(new Uint8Array(size));
const hex = bytes => Array.from(bytes, b => b.toString(16).padStart(2, "0")).join("");

function validate(secret) {
  if (!/^[0-9a-f]{64}$/.test(secret)) throw new Error("Invalid pairing secret");
}

// The secret is uniformly random. The relay learns a room digest only.
// Distinct domains prevent using a room ID or a reflected packet as a key.
async function derive(secret, host) {
  const digest = label => crypto.subtle.digest("SHA-256", utf8.encode("scubadive/v1/" + label + "/" + secret));
  const key = async (label, usage) => crypto.subtle.importKey("raw", await digest(label), "AES-GCM", false, [usage]);
  const room = hex(new Uint8Array(await digest("room")));
  const tx = await key(host ? "host" : "phone", "encrypt");
  const rx = await key(host ? "phone" : "host", "decrypt");
  return {
    room,
    async seal(message) {
      const iv = random(12);
      const data = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, tx, utf8.encode(JSON.stringify(message)));
      const packet = new Uint8Array(12 + data.byteLength);
      packet.set(iv);
      packet.set(new Uint8Array(data), 12);
      return btoa(String.fromCharCode(...packet));
    },
    async open(text) {
      if (typeof text !== "string" || text.length > 65536) throw new Error("Invalid signaling packet");
      const packet = Uint8Array.from(atob(text), c => c.charCodeAt(0));
      const data = await crypto.subtle.decrypt({ name: "AES-GCM", iv: packet.subarray(0, 12) }, rx, packet.subarray(12));
      return JSON.parse(new TextDecoder().decode(data));
    },
  };
}

// Legacy clients and the native iPhone app need a complete SDP. Bound the wait
// so that candidates on the local network can still be tried.
async function describe(pc, description) {
  await pc.setLocalDescription(description);
  if (pc.iceGatheringState !== "complete") {
    await new Promise(resolve => {
      const finish = () => {
        clearTimeout(timer);
        pc.removeEventListener("icegatheringstatechange", changed);
        resolve();
      };
      const changed = () => {
        if (pc.iceGatheringState === "complete") finish();
      };
      const timer = setTimeout(finish, 4500);
      pc.addEventListener("icegatheringstatechange", changed);
    });
  }
  return pc.localDescription.sdp;
}

export function createLink({ host, secret, onOpen, onClose, iceServers = [] }) {
  validate(secret);
  let current;
  let closed = false;
  let retryTimer;
  let delay = 500;

  function reset(attempt, immediate = false) {
    if (closed || current !== attempt) return;
    current = undefined;
    clearTimeout(retryTimer);
    if (attempt) {
      clearTimeout(attempt.deadline);
      attempt.ws?.close();
      attempt.pc?.close();
    }
    const wait = immediate ? 0 : delay + Math.random() * 350;
    if (!immediate) delay = Math.min(delay * 2, 8000);
    retryTimer = setTimeout(start, wait);
    if (attempt?.live) onClose();
  }

  function start() {
    if (closed || current) return;
    const attempt = current = {};
    attempt.deadline = setTimeout(() => reset(attempt), 75000);
    connect(attempt, secret).catch(() => reset(attempt));
  }

  async function connect(attempt, invitation) {
    const cipher = await derive(invitation, host);
    if (current !== attempt) return;
    const ws = attempt.ws = new WebSocket("wss://scubadive.dev/signal/" + cipher.room + (host ? "?host" : ""));
    const fail = () => reset(attempt);
    let phase = "waiting";
    // A peer may close its socket just before our second channel opens.
    ws.onclose = ws.onerror = () => {
      if (!attempt.live && phase !== "connecting") fail();
    };

    const channels = new Map();
    const early = [];
    // Channels can open in either order. Preserve a small initial hello
    // until the application has installed its own message handlers.
    function buffer(event) {
      if (early.length >= 8) return fail();
      early.push([event.target, event.data]);
    }
    function attach(channel) {
      if (current !== attempt) return channel.close();
      if (!["control", "pictures"].includes(channel.label) || channels.has(channel.label)) return fail();
      channels.set(channel.label, channel);
      channel.binaryType = "arraybuffer";
      channel.addEventListener("message", buffer);
      channel.addEventListener("close", fail);
      channel.addEventListener("error", fail);
      function ready() {
        if (current !== attempt || attempt.live || channels.size !== 2) return;
        const control = channels.get("control");
        const pictures = channels.get("pictures");
        if (control.readyState !== "open" || pictures.readyState !== "open") return;
        attempt.live = true;
        clearTimeout(attempt.deadline);
        delay = 500;
        ws.close();
        for (const dc of channels.values()) dc.removeEventListener("message", buffer);
        onOpen(control, pictures);
        for (const [dc, data] of early) {
          if (current === attempt) dc.dispatchEvent(new MessageEvent("message", { data }));
        }
        early.length = 0;
      }
      channel.addEventListener("open", ready);
      ready();
    }

    // Encrypt in order so the SDP always arrives before its candidates.
    let sending = Promise.resolve();
    function send(message) {
      sending = sending.then(async () => {
        if (current !== attempt || attempt.live) return;
        const packet = await cipher.seal(message);
        if (current === attempt && ws.readyState === WebSocket.OPEN) ws.send(packet);
      });
      return sending;
    }

    let trickle = false;
    async function local(description, echo) {
      const message = { type: description.type, echo };
      if (host) message.nonce = nonce;
      if (!trickle) {
        message.sdp = await describe(pc, description);
        return send(message);
      }
      // Safari may emit candidates before setLocalDescription resolves.
      const buffered = [];
      let announced = false;
      const publish = candidate => send({ type: "ice", echo, candidate }).catch(fail);
      pc.onicecandidate = ({candidate}) => {
        if (!candidate || attempt.live || current !== attempt) return;
        if (!announced) buffered.push(candidate.toJSON());
        else publish(candidate.toJSON());
      };
      await pc.setLocalDescription(description);
      await send({ ...message, trickle: true, sdp: description.sdp });
      announced = true;
      for (const candidate of buffered) publish(candidate);
    }

    // The phone challenges the offer and the host challenges the answer.
    // Previously recorded descriptions cannot authorize a new transport.
    const nonce = hex(random(16));
    let pc;
    async function receive(text) {
      if (current !== attempt || attempt.live) return;
      if (phase === "waiting") {
        if (text !== "paired") return fail();
        clearTimeout(attempt.deadline);
        attempt.deadline = setTimeout(fail, 25000);
        pc = attempt.pc = new RTCPeerConnection({
          iceServers: [{ urls: "stun:stun.cloudflare.com:3478" }, ...iceServers],
        });
        pc.onconnectionstatechange = () => {
          if (["failed", "closed", "disconnected"].includes(pc.connectionState)) fail();
        };
        pc.oniceconnectionstatechange = () => {
          if (["failed", "closed", "disconnected"].includes(pc.iceConnectionState)) fail();
        };
        if (host) {
          phase = "hello";
          attach(pc.createDataChannel("control", { ordered: true }));
          attach(pc.createDataChannel("pictures", { ordered: true }));
        } else {
          pc.ondatachannel = event => attach(event.channel);
          phase = "offer";
          await send({ type: "hello", nonce, trickle: true });
        }
        return;
      }
      const message = await cipher.open(text);
      if (current !== attempt || attempt.live) return;
      if (phase === "connecting") {
        if (trickle && message.type === "ice" && message.echo === nonce && message.candidate) {
          // A single unsupported route need not abort other viable routes.
          await pc.addIceCandidate(message.candidate).catch(() => {});
        }
        return;
      }
      if (message.type !== phase) return fail();
      if (phase === "hello") {
        trickle = message.trickle === true;
        phase = "answer";
        await local(await pc.createOffer(), message.nonce);
      } else {
        if (message.echo !== nonce) return fail();
        await pc.setRemoteDescription({ type: phase, sdp: message.sdp });
        if (phase === "offer") {
          trickle = message.trickle === true;
          await local(await pc.createAnswer(), message.nonce);
        }
        phase = "connecting";
      }
    }
    let queue = Promise.resolve();
    ws.onmessage = event => {
      queue = queue.then(() => receive(event.data)).catch(fail);
    };
  }

  start();
  return {
    rotate(next) {
      validate(next);
      secret = next;
    },
    retry() {
      reset(current, true);
    },
    close() {
      if (closed) return;
      const attempt = current;
      closed = true;
      current = undefined;
      clearTimeout(retryTimer);
      if (!attempt) return;
      clearTimeout(attempt.deadline);
      attempt.ws?.close();
      attempt.pc?.close();
      if (attempt.live) onClose();
    },
  };
}
