// Both native clients use the same JSON wire format. Validate at the boundary
// so untrusted fields cannot become local HTTP paths, methods or headers.
export type Signal =
  | { type: "hello"; nonce: string; trickle?: boolean }
  | { type: "offer"; nonce: string; echo: string; sdp: string; trickle?: boolean }
  | { type: "answer"; echo: string; sdp: string; trickle?: boolean }
  | { type: "ice"; echo: string; candidate: RTCIceCandidateInit };

export type LiveOffer = {sdp: string; hint: string};
export type Command =
  | { path: "/live"; live: LiveOffer }
  | { path: "/pair"; code: string }
  | { path: "/start" | "/test-start" | "/skydive/mute" | "/mute" | "/disconnect"; turn: number }
  | { path: "/audio"; turn: number; seq: number; audio: string }
  | { path: "/ping" | "/frame" | "/end" | "/skydive/open" | "/skydive/stop" | "/skydive/input-mac" | "/skydive/input-phone" };
export type RequestMessage = Command & { id: number; key: string };
export type Session = { key: string; screen: boolean; canShare?: boolean; skydive?: boolean };
export type Reply =
  | { screen: boolean }
  | { unpaired: true }
  | { id: number; status: number; live?: { sdp: string }; session?: Session; skydive?: boolean; input?: boolean; voiceTools?: boolean };

const secret = /^[0-9a-f]{64}$/;
const nonce = /^[0-9a-f]{32}$/;
function valid(condition: unknown): asserts condition {
  if (!condition) throw new Error("Invalid WebRTC message");
}
function object(value: unknown): asserts value is Record<string, unknown> {
  valid(value !== null && typeof value === "object" && !Array.isArray(value));
}
function positive(value: unknown): asserts value is number {
  valid(typeof value === "number" && Number.isSafeInteger(value) && value > 0);
}
function requestID(value: unknown): asserts value is number {
  positive(value);
  valid(value <= 0xffffffff);
}

export function readSignal(value: unknown): Signal {
  object(value);
  const { type, echo, sdp, candidate } = value;
  const trickle = value.trickle === true;
  if (type !== "hello") valid(typeof echo === "string" && nonce.test(echo));
  switch (type) {
    case "hello":
      valid(typeof value.nonce === "string" && nonce.test(value.nonce));
      return { type, nonce: value.nonce, trickle };
    case "offer":
      valid(typeof value.nonce === "string" && nonce.test(value.nonce));
      valid(typeof sdp === "string" && !!sdp && typeof echo === "string");
      return { type, nonce: value.nonce, sdp, echo, trickle };
    case "answer":
      valid(typeof sdp === "string" && !!sdp && typeof echo === "string");
      return { type, sdp, echo, trickle };
    case "ice": {
      object(candidate);
      const { candidate: route, sdpMLineIndex, sdpMid } = candidate;
      valid(typeof echo === "string" && typeof route === "string");
      valid(sdpMLineIndex == null || sdpMLineIndex === 0);
      valid(sdpMid == null || typeof sdpMid === "string");
      return { type, echo, candidate: { candidate: route, sdpMLineIndex, sdpMid } };
    }
    default: throw new Error("Unknown signaling message");
  }
}

export function readRequest(value: unknown): RequestMessage {
  object(value);
  const { id, key, path, turn, seq, code, audio } = value;
  requestID(id);
  valid(typeof key === "string" && secret.test(key));
  switch (path) {
    case "/live": {
      object(value.live);
      const {sdp, hint} = value.live;
      valid(typeof sdp === "string" && sdp.startsWith("v=0") && sdp.length <= 24576);
      valid(typeof hint === "string" && new TextEncoder().encode(hint).length <= 300);
      return {id, key, path, live: {sdp, hint}};
    }
    case "/pair":
      valid(typeof code === "string" && /^\d{6}$/.test(code));
      return { id, key, path, code };
    case "/mute": case "/start": case "/test-start": case "/skydive/mute": case "/disconnect":
      positive(turn);
      return { id, key, path, turn };
    case "/audio":
      positive(turn);
      positive(seq);
      valid(typeof audio === "string" && audio.length === 5120 && /^[A-Za-z0-9+/]+$/.test(audio));
      return { id, key, path, turn, seq, audio };
    case "/ping": case "/frame": case "/end": case "/skydive/open": case "/skydive/stop": case "/skydive/input-mac": case "/skydive/input-phone":
      return { id, key, path };
    default: throw new Error("Unknown request");
  }
}

export function readSession(value: unknown): Session {
  object(value);
  const { key, screen, canShare, skydive } = value;
  valid(typeof key === "string" && secret.test(key) && typeof screen === "boolean");
  valid(skydive === undefined || typeof skydive === "boolean");
  valid(canShare === undefined || typeof canShare === "boolean");
  return { key, screen, canShare, skydive };
}

export function readReply(value: unknown): Reply {
  object(value);
  const { id, status, screen, skydive, input, voiceTools } = value;
  if (id === undefined) {
    if (value.unpaired === true) return { unpaired: true };
    valid(typeof screen === "boolean");
    return { screen };
  }
  requestID(id);
  valid(typeof status === "number" && Number.isInteger(status) && status >= 200 && status <= 599);
  valid(skydive === undefined || typeof skydive === "boolean");
  const session = value.session === undefined ? undefined : readSession(value.session);
  valid(input === undefined || typeof input === "boolean");
  valid(voiceTools === undefined || typeof voiceTools === "boolean");
  return { id, status, session, skydive, ...(input === undefined ? {} : {input}),
    ...(voiceTools === undefined ? {} : {voiceTools}) };
}
