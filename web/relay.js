// Local WKWebView only. The menu app owns the QR and confirms on stdin.
import { hostBridge } from "./transport.js";
const secret = location.hash.slice(1);
history.replaceState(null, "", "/relay");
if (location.hostname === "127.0.0.1" && /^[0-9a-f]{64}$/.test(secret)) {
  const link = hostBridge(secret);
  window.scubadiveScreen = enabled => link.screen(enabled);
  window.scubadiveUnpair = () => link.unpair();
  window.scubadiveReady = true;
  dispatchEvent(new Event("scubadive-ready"));
  window.addEventListener("pagehide", () => link.close(), { once: true });
}
