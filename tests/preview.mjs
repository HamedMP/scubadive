import {readFile} from "node:fs/promises";
// Test the built site before deployment. WebRTC still uses real signaling.
export async function preview(page) {
  if (!process.argv.includes("--preview")) return;
  await page.route("https://scubadive.dev/**", async route => {
    const path = new URL(route.request().url()).pathname;
    const file = path === "/" || path === "/pair" ? "/index.html" : path;
    if (!/^\/[\w.-]+\.(js|css|html|svg|ico|jpg|png|woff2)$/.test(file) && !/^\/art\/[a-zA-Z0-9_.-]+\.(svg|png)$/.test(file) && !/^\/shots\/[a-z-]+\.png$/.test(file)) return route.abort();
    const headers = {};
    if (file === "/index.html") {
      const policy = await readFile("target/worker-assets/_headers", "utf8");
      headers["Content-Security-Policy"] = policy.match(/Content-Security-Policy: (.+)/)[1];
    }
    return route.fulfill({ path: "target/worker-assets" + file, headers });
  });
}

// CI exchanges the encrypted signaling packets in memory. The browser still
// performs the full handshake and sends data through real WebRTC channels.
const rooms = new Map();
export async function localSignaling(page) {
  await page.addInitScript(() => {
    window.RTCPeerConnection = class extends RTCPeerConnection {
      constructor(config) {
        super({...config, iceServers: []});
        this.addEventListener("iceconnectionstatechange", () => console.log("Test ICE state", this.iceConnectionState));
        this.addEventListener("icecandidate", ({candidate}) => {
          if (!candidate) console.log("Test ICE gathering complete");
          else console.log("Test ICE candidate", candidate.protocol, candidate.type,
            candidate.address?.endsWith(".local") ? "mdns" : "ip");
        });
      }
    };
  });
  await page.routeWebSocket(/^wss:\/\/scubadive\.dev\/signal\//, socket => {
    const {pathname,search} = new URL(socket.url());
    const role = search === "?host" ? "host" : "phone";
    const other = role === "host" ? "phone" : "host";
    console.log("Local signaling joined",role);
    const room = rooms.get(pathname) || {};
    rooms.set(pathname,room);
    room[role]?.close();
    room[role] = socket;
    socket.onClose(() => {
      if (room[role] !== socket) return;
      delete room[role];
      if (!room[other]) rooms.delete(pathname);
    });
    socket.onMessage(payload => {
      if (room[role] === socket) room[other]?.send(payload);
    });
    if (room[other]) {
      room[other].send("paired");
      socket.send("paired");
    }
  });
}
