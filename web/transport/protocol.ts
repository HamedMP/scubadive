// Both native clients use the same JSON wire format. Validate at the boundary
// so untrusted fields cannot become local HTTP paths, methods or headers.
export type Signal =
  | { type: "hello"; nonce: string; trickle?: boolean }
  | { type: "offer"; nonce: string; echo: string; sdp: string; trickle?: boolean }
  | { type: "answer"; echo: string; sdp: string; trickle?: boolean }
  | { type: "ice"; echo: string; candidate: RTCIceCandidateInit };

// Swift verifies freshness and authentication. Unsigned legacy offers are
// eligible only for a separate, explicit one-call approval on the Mac.
export type LiveOffer = {sdp: string; hint: string} & (
  {ts: string; mac: string; mode?: "mac" | "macHandsFree"} | {ts?: never; mac?: never; mode?: never}
);
export type LiveReview = {nonce:string; text:string; preview:boolean; approve?:string};
type CanvasMark = {
  kind:"box" | "oval" | "line" | "arrow" | "label" | "path";
  color:string; fill?:string; width?:number; d?:string;
  x:number; y:number; x2:number; y2:number; label:string;
};
type LiveCanvas = {title:string; text:string; style:"numbered" | "checklist"; items:string[]; drawing:CanvasMark[]};
export type LiveControl =
  | {path: "/live/review"; knownCanvasID?:string}
  | {path: "/live/workspace"; workspaceID:string; away:boolean}
  | {path: "/live/frame" | "/live/end"}
  | {path: "/live/preview"; nonce:string}
  | {path: "/live/decision"; nonce:string; approved:boolean};
export type Command =
  | LiveControl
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
  | { id: number; status: number; live?: { sdp: string }; review?: LiveReview; canvas?: LiveCanvas; canvasID?: string;
      canvasCleared?:boolean; session?: Session; skydive?: boolean; input?: boolean; voiceTools?: boolean };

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

function reviewNonce(value:unknown): asserts value is string {
  valid(typeof value === "string" && /^[A-Za-z0-9_-]{16,128}$/.test(value));
}

export function readReview(value:unknown): LiveReview {
  object(value);
  const {nonce,text,preview,approve} = value;
  reviewNonce(nonce);
  valid(typeof text === "string" && text.trim().length > 0 && new TextEncoder().encode(text).length <= 8192);
  valid(typeof preview === "boolean");
  const review: LiveReview = {nonce,text,preview};
  if (typeof approve === "string" &&
      ["Allow once","Open browser","Open app","Insert text","Visit once","Save on Mac"].includes(approve)) {
    review.approve = approve;
  }
  valid(new TextEncoder().encode(JSON.stringify(review)).length <= 24 * 1024);
  return review;
}

// Match the native LiveCanvas parser. Build a fresh document at the relay
// boundary so only plain text and known drawing primitives reach the phone.
function canvasText(raw:unknown, limit:number, multiline = false): string {
  valid(typeof raw === "string" && raw.length <= limit && new TextEncoder().encode(raw).length <= limit);
  valid(!/[\x00-\x08\x0b-\x1f\x7f-\x9f\u2028-\u202e\u2066-\u2069]/u.test(raw));
  valid(multiline || !/[\n\t]/.test(raw));
  return raw.trim();
}

// Match CanvasPaint in CanvasVector.swift. A CSS expression or URL is never paint.
const canvasPaints = new Set(`
  none ink teal blue amber rose aliceblue antiquewhite aqua aquamarine azure beige bisque black
  blanchedalmond blueviolet brown burlywood cadetblue chartreuse chocolate coral cornflowerblue
  cornsilk crimson cyan darkblue darkcyan darkgoldenrod darkgray darkgreen darkgrey darkkhaki
  darkmagenta darkolivegreen darkorange darkorchid darkred darksalmon darkseagreen darkslateblue
  darkslategray darkslategrey darkturquoise darkviolet deeppink deepskyblue dimgray dimgrey
  dodgerblue firebrick floralwhite forestgreen fuchsia gainsboro ghostwhite gold goldenrod gray green
  greenyellow grey honeydew hotpink indianred indigo ivory khaki lavender lavenderblush lawngreen
  lemonchiffon lightblue lightcoral lightcyan lightgoldenrodyellow lightgray lightgreen lightgrey
  lightpink lightsalmon lightseagreen lightskyblue lightslategray lightslategrey lightsteelblue
  lightyellow lime limegreen linen magenta maroon mediumaquamarine mediumblue mediumorchid
  mediumpurple mediumseagreen mediumslateblue mediumspringgreen mediumturquoise mediumvioletred
  midnightblue mintcream mistyrose moccasin navajowhite navy oldlace olive olivedrab orange orangered
  orchid palegoldenrod palegreen paleturquoise palevioletred papayawhip peachpuff peru pink plum
  powderblue purple rebeccapurple red rosybrown royalblue saddlebrown salmon sandybrown seagreen
  seashell sienna silver skyblue slateblue slategray slategrey snow springgreen steelblue tan thistle
  tomato turquoise violet wheat white whitesmoke yellow yellowgreen
`.trim().split(/\s+/));

function readPaint(value:unknown): asserts value is string {
  valid(typeof value === "string" && value.length <= 24 &&
    (/^#[0-9a-f]{3}([0-9a-f]{3})?$/i.test(value) ||
      (/^[a-z]+$/i.test(value) && canvasPaints.has(value.toLowerCase()))));
}

function readMark(raw:unknown): CanvasMark {
  object(raw);
  const {kind,color,x,y,x2,y2,fill,width,d} = raw;
  valid(kind === "box" || kind === "oval" || kind === "line" || kind === "arrow" || kind === "label" || kind === "path");
  readPaint(color);
  if (fill !== undefined) readPaint(fill);
  valid(width === undefined || (typeof width === "number" && width >= 0 && width <= 10));
  // Both native clients parse the complete path grammar and enforce geometry limits.
  // Only short ASCII path data may cross the relay.
  if (kind === "path") {
    valid(typeof d === "string" && d.length <= 4096 && /^[Mm]/.test(d.trimStart()) &&
      /^[MmLlHhVvCcQqZz0-9.,+ \t\r\n-]+$/.test(d));
  } else valid(d === undefined || d === "");
  const coordinate = (n:unknown, max:number): n is number =>
    typeof n === "number" && Number.isInteger(n) && n >= 0 && n <= max;
  valid(coordinate(x,100) && coordinate(x2,100) && coordinate(y,60) && coordinate(y2,60));
  const label = canvasText(raw.label,96);
  if (kind === "path") valid(!label);
  else if (kind === "line" || kind === "arrow") valid(!label && (x !== x2 || y !== y2));
  else valid(x < x2 && y < y2 && (kind !== "label" || !!label));
  return {kind,color,x,y,x2,y2,label,
    ...(fill !== undefined && {fill}), ...(width !== undefined && {width}), ...(d !== undefined && {d})};
}

export function validCanvasID(value:unknown): value is string {
  return typeof value === "string" && /^[a-f\d]{8}-(?:[a-f\d]{4}-){3}[a-f\d]{12}$/i.test(value);
}

export function readCanvas(raw:unknown, canvasID:unknown): {canvas:LiveCanvas; canvasID:string} {
  valid(validCanvasID(canvasID));
  object(raw);
  const title = canvasText(raw.title,180), text = canvasText(raw.text,8192,true);
  const {style} = raw;
  valid(style === "numbered" || style === "checklist");
  valid(Array.isArray(raw.items) && raw.items.length <= 24 && Array.isArray(raw.drawing) && raw.drawing.length <= 96);
  const items = raw.items.map(item => canvasText(item,640));
  const drawing = raw.drawing.map(readMark);
  valid(title && !items.includes("") && (text || items.length || drawing.length));
  const canvas: LiveCanvas = {title,text,style,items,drawing};
  valid(new TextEncoder().encode(JSON.stringify(canvas)).length <= 16 * 1024);
  return {canvas,canvasID};
}

export function readRequest(value: unknown): RequestMessage {
  object(value);
  const { id, key, path, turn, seq, code, audio } = value;
  requestID(id);
  valid(typeof key === "string" && secret.test(key));
  switch (path) {
    case "/live": {
      object(value.live);
      const {sdp, hint, ts, mac, mode} = value.live;
      valid(typeof sdp === "string" && sdp.startsWith("v=0") && sdp.length <= 24576);
      valid(typeof hint === "string" && new TextEncoder().encode(hint).length <= 300);
      if (ts === undefined && mac === undefined && mode === undefined) return {id, key, path, live: {sdp, hint}};
      valid(typeof ts === "string" && /^[1-9][0-9]{9}$/.test(ts));
      valid(typeof mac === "string" && secret.test(mac));
      valid(mode === undefined || mode === "mac" || mode === "macHandsFree");
      return {id, key, path, live: {sdp, hint, ts, mac, ...(mode ? {mode} : {})}};
    }
    case "/live/review":
      return validCanvasID(value.knownCanvasID) ? {id,key,path,knownCanvasID:value.knownCanvasID} : {id,key,path};
    case "/live/workspace":
      valid(validCanvasID(value.workspaceID) && typeof value.away === "boolean");
      return {id,key,path,workspaceID:value.workspaceID,away:value.away};
    case "/live/frame": case "/live/end":
      return {id,key,path};
    case "/live/preview":
      reviewNonce(value.nonce);
      return {id,key,path,nonce:value.nonce};
    case "/live/decision":
      reviewNonce(value.nonce);
      valid(typeof value.approved === "boolean");
      return {id,key,path,nonce:value.nonce,approved:value.approved};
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
