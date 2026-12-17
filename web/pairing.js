// One approved peer per browser profile. Only a wrapped credential is kept
// in localStorage. The non-exportable wrapping key lives in IndexedDB.
// Both stores belong to this origin, so all same-origin scripts must be trusted.
const record = "scubadive.pair.v1";
const offline = "scubadive.offline";
const owner = "scubadive.tab";
const here = crypto.randomUUID();
let active;
let unwatch;

function wrappingKey(candidate) {
  return new Promise((resolve, reject) => {
    const open = indexedDB.open("scubadive", 1);
    open.onupgradeneeded = () => open.result.createObjectStore("keys");
    open.onerror = open.onblocked = () => reject(new Error("Device storage unavailable"));
    open.onsuccess = () => {
      const db = open.result;
      const tx = db.transaction("keys", candidate ? "readwrite" : "readonly");
      const store = tx.objectStore("keys");
      const get = store.get("local");
      get.onsuccess = () => {
        if (!get.result && candidate) store.put(candidate, "local");
      };
      tx.oncomplete = () => resolve(get.result || candidate);
      tx.onabort = () => reject(tx.error);
      db.close();
    };
  });
}

// A second tab takes over the transport. Never run two offerers, microphones
// or media receivers against the same saved peer.
export function claimPair(onRelease) {
  if (!active) return;
  unwatch?.();
  function release() {
    if (unwatch !== detach) return;
    detach();
    active = undefined;
    onRelease();
  }
  function check() {
    try {
      if (localStorage.getItem(owner) === here && localStorage.getItem(record) === active) return;
    } catch {
      // Storage access can be revoked while the microphone is live.
    }
    release();
  }
  function detach() {
    window.removeEventListener("storage", check);
    window.removeEventListener("pageshow", check);
    unwatch = undefined;
  }
  unwatch = detach;
  try {
    if (localStorage.getItem(record) !== active) return queueMicrotask(release);
    localStorage.setItem(owner, here);
  } catch {
    // Let the caller finish setting up the transport before tearing it down.
    return queueMicrotask(release);
  }
  window.addEventListener("storage", check);
  window.addEventListener("pageshow", check);
}

export async function savePair(session) {
  try {
    const candidate = await crypto.subtle.generateKey({name:"AES-GCM",length:256}, false, ["encrypt","decrypt"]);
    const key = await wrappingKey(candidate);
    const iv = crypto.getRandomValues(new Uint8Array(12));
    const data = await crypto.subtle.encrypt({name:"AES-GCM", iv}, key, new TextEncoder().encode(JSON.stringify(session)));
    const value = btoa(String.fromCharCode(...iv, ...new Uint8Array(data)));
    localStorage.setItem(record, value);
    active = value;
    return true;
  } catch {
    return false;
  }
}

export async function savedPair() {
  try {
    const value = localStorage.getItem(record);
    if (!value) return;
    const bytes = Uint8Array.from(atob(value), c => c.charCodeAt(0));
    const key = await wrappingKey();
    const data = await crypto.subtle.decrypt({name:"AES-GCM", iv:bytes.subarray(0,12)}, key, bytes.subarray(12));
    const session = JSON.parse(new TextDecoder().decode(data));
    if (!/^[0-9a-f]{64}$/.test(session.key) || localStorage.getItem(record) !== value) return;
    active = value;
    return session;
  } catch {
    // A private browser or a cleared site key still allows one-time pairing.
  }
}

// Match the encrypted record's random IV. Replacing a pairing never carries
// an old offline preference to the new device or exposes the pairing key.
export function setDisconnected(value) {
  try {
    if (!active || localStorage.getItem(record) !== active || localStorage.getItem(owner) !== here) return false;
    if (value) localStorage.setItem(offline, active.slice(0, 16));
    else localStorage.removeItem(offline);
    return true;
  } catch { return false; }
}

export function isDisconnected() {
  try { return !!active && localStorage.getItem(offline) === active.slice(0, 16); }
  catch { return false; }
}

export function forgetPair() {
  unwatch?.();
  if (!active) return;
  const previous = active;
  active = undefined;
  try {
    if (localStorage.getItem(record) === previous) {
      localStorage.removeItem(record);
      localStorage.removeItem(owner);
      localStorage.removeItem(offline);
    }
  } catch {
    // Local storage failures must never prevent stopping capture or /end.
  }
}
