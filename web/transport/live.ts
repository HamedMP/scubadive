import {validCanvasID, readCanvas, readReview, type LiveControl, type LiveOffer, type LiveReview, type Reply, type RequestMessage} from "./protocol.ts";

export type NativeControl = (command: LiveControl) => Promise<unknown>;

// One instance per authenticated RTC channel. An invitation, a restored
// pairing, and even a successful voice-only call confer no Mac access.
export function liveRelay(
  connected: () => boolean,
  reply: (message: Reply) => void,
  picture: (id: number, data: Uint8Array) => boolean,
  authorize?: (offer: LiveOffer) => Promise<string>,
  control?: NativeControl,
) {
  let closed = false, opening = false, ending = false;
  let call: {workspaceID?:string; frameEpoch:number; switching:boolean; away:boolean; review?: LiveReview; seen?: string; reviewing: boolean; streaming: boolean} | undefined;

  async function handle(request: RequestMessage & ({path:"/live"} | LiveControl)) {
    const {id,key:_,...command} = request;
    const status = (status:number) => { if (connected() && !closed) reply({id,status}); };
    if (closed || !authorize || !connected()) {
      if (connected()) reply({id,status:403});
      return;
    }
    if (command.path === "/live") {
      const mac = command.live.mode === "mac" || command.live.mode === "macHandsFree";
      if (call || opening || ending || (mac && !control)) return status(403);
      opening = true;
      try {
        const sdp = await authorize(command.live);
        if (!connected() || closed) return;
        if (typeof sdp !== "string" || !sdp.startsWith("v=0") || sdp.length >= 24576) return status(403);
        // The phone measures the JSON body after escaping, including CRLFs.
        if (new TextEncoder().encode(JSON.stringify({sdp})).length > 24 * 1024) return status(503);
        if (mac) call = {reviewing:false,streaming:false,frameEpoch:0,switching:false,away:false};
        reply({id,status:200,live:{sdp}});
      } finally { opening = false; }
      return;
    }
    const active = call;
    if (!active || !control) return status(403);
    const frame = command.path === "/live/frame";
    const epoch = active.frameEpoch;
    const end = command.path === "/live/end";
    if (end) {
      // Revoke first, before an outstanding image or review can come back.
      call = undefined;
      ending = true;
    } else if (frame) {
      if (active.switching || active.away) return status(204);
      if (active.streaming) return status(409);
      active.streaming = true;
    } else {
      if (active.reviewing) return status(409);
      if (command.path === "/live/workspace") {
        if (active.review || active.workspaceID !== command.workspaceID) return status(409);
        active.workspaceID = undefined;
        // Fence captures and queued sends, even if the user moves back quickly.
        active.frameEpoch++;
        active.switching = true;
      }
      if ("nonce" in command && command.nonce !== active.review?.nonce) return status(409);
      if (command.path === "/live/preview" && !active.review?.preview) return status(409);
      if (command.path === "/live/decision") {
        if (command.approved && active.review?.preview && active.seen !== command.nonce) return status(409);
        active.review = undefined;
        active.seen = undefined;
      }
      active.reviewing = true;
    }
    try {
      // Only the validated command crosses into Swift, never the bearer or ID.
      const result = await control(command);
      if (!connected() || closed || (!end && call !== active)) return;
      if (frame && epoch !== active.frameEpoch) return status(204);
      if (!result || typeof result !== "object") return status(503);
      const {status:code,review,jpeg,canvas,canvasID,canvasCleared,workspaceID,away,canSwitch} = result as Record<string,unknown>;
      if (code === 410) call = undefined;
      if (typeof code !== "number" || !Number.isInteger(code)) return status(503);
      if (code >= 400 && code <= 599) return status(code);
      if (frame && code === 204) return status(204);
      if (command.path === "/live/workspace" && code === 204) active.away = command.away;
      if (end || command.path === "/live/workspace" || command.path === "/live/decision") return status(code === 204 ? 204 : 503);
      if (code !== 200) return status(503);
      if (command.path === "/live/review") {
        const next = review === undefined ? undefined : readReview(review);
        if (next?.nonce !== active.review?.nonce) active.seen = undefined;
        active.review = next;
        const message = {id,status:200,...(next && {review:next})};
        active.workspaceID = undefined;
        // A move can also originate on the Mac.
        if (active.away !== (away === true)) active.frameEpoch++;
        active.away = away === true;
        if (validCanvasID(workspaceID) && typeof away === "boolean" && typeof canSwitch === "boolean") {
          if (canSwitch && !next) active.workspaceID = workspaceID;
          Object.assign(message,{workspaceID,away,canSwitch:!!active.workspaceID});
        }
        if (canvas !== undefined || canvasID !== undefined) {
          // iOS accepts 25 KiB including JSON escaping. Never crowd out a
          // decision. The next poll gets the current document again.
          try {
            const document = readCanvas(canvas,canvasID);
            if (new TextEncoder().encode(JSON.stringify({...message,...document})).length <= 25 * 1024) {
              Object.assign(message,document);
            }
          } catch {
            if (!next) return status(503);
          }
        } else if (canvasCleared === true && command.knownCanvasID) {
          Object.assign(message,{canvasCleared:true});
        }
        reply(message);
        return;
      }
      if (typeof jpeg !== "string" || jpeg.length > 2796204 || !jpeg.startsWith("/9j/")) return status(503);
      // An annotated preview and screen frame may arrive together. Let the
      // previous image drain without delaying decisions, mute or end.
      const bytes = Uint8Array.from(atob(jpeg), c=>c.charCodeAt(0));
      const deadline = performance.now() + 2000;
      while (!picture(id,bytes)) {
        await new Promise(resolve=>setTimeout(resolve,25));
        if (closed || !connected() || call !== active) return;
        if (frame && epoch !== active.frameEpoch) return status(204);
        if (performance.now() >= deadline) return status(503);
      }
      if (command.path === "/live/preview") active.seen = command.nonce;
    } finally {
      if (end) ending = false;
      else if (frame) active.streaming = false;
      else {
        if (command.path === "/live/workspace") active.switching = false;
        active.reviewing = false;
      }
    }
  }
  return {handle, close() { closed = true; call = undefined; }};
}
