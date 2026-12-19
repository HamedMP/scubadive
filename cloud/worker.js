import { DurableObject } from "cloudflare:workers";
import { account } from "./account.js";
import { consume, live } from "./live.js";

export class LiveInvite extends DurableObject {
  async consume(expiry) {
    return consume(this.ctx.storage, expiry);
  }
}

// Pairing signaling and optional hosted session creation are separate endpoints.
export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (url.pathname === "/api/account") return account(request, env);
    if (url.pathname === "/api/live") return live(request, env);
    const match = /^\/signal\/([a-f0-9]{64})$/.exec(url.pathname);
    if (!match || (url.search && url.search !== "?host") || request.method !== "GET") return new Response(null, {status:404});
    const origin = request.headers.get("Origin");
    const role = origin === "https://scubadive.dev" ? (url.search === "?host" ? "host" : "phone") :
      /^http:\/\/127\.0\.0\.1:[0-9]{1,5}$/.test(origin) ? "host" : null;
    if (!role) return new Response(null, {status:403});
    if (request.headers.get("Upgrade")?.toLowerCase() !== "websocket")
      return new Response(null, {status:426});
    const {success} = await env.JOIN_LIMIT.limit({key: request.headers.get("CF-Connecting-IP") || "unknown"});
    if (!success) return new Response(null, {status:429});
    const room = env.ROOMS.get(env.ROOMS.idFromName(match[1]));
    return room.fetch("https://room/" + role, {headers: {Upgrade:"websocket"}});
  }
};

export class Rendezvous extends DurableObject {
  async fetch(request) {
    const role = new URL(request.url).pathname.slice(1);
    const current = [];
    for (const socket of this.ctx.getWebSockets()) {
      if (socket.readyState !== 1) continue;
      if (this.ctx.getTags(socket).includes(role)) socket.close(1000,"Replaced");
      else current.push(socket);
    }
    const [client, server] = Object.values(new WebSocketPair());
    this.ctx.acceptWebSocket(server, [role]);
    server.serializeAttachment({count:0});
    await this.ctx.storage.setAlarm(Date.now() + 125000);
    if (current.length === 1) {
      current[0].send("paired");
      server.send("paired");
    }
    return new Response(null, {status:101, webSocket:client});
  }
  webSocketMessage(socket, message) {
    const state = socket.deserializeAttachment();
    if (typeof message !== "string" || message.length > 65536 || message.length < 24 ||
        ++state.count > 128) {
      socket.close(1008,"Invalid signaling message");
      return;
    }
    socket.serializeAttachment(state);
    for (const other of this.ctx.getWebSockets()) {
      if (other !== socket && other.readyState === 1) other.send(message);
    }
  }
  async alarm() {
    for (const peer of this.ctx.getWebSockets()) peer.close(1000,"Pairing window ended");
  }
}
