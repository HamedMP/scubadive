import { test } from "node:test";
import assert from "node:assert/strict";

const record = "scubadive.pair.v1";
const owner = "scubadive.tab";
const session = { key: "a".repeat(64), screen: true, canShare: false };
const denied = () => { throw new DOMException("Storage denied", "SecurityError"); };

// Each import represents a fresh tab. Only the storage APIs are simulated.
// Real WebCrypto handles the non-exportable key and authenticated ciphertext.
let tabId = 0;
const tab = () => import("../web/pairing.js?tab=" + ++tabId);

function storage(t) {
  const values = new Map();
  const keys = new Map();
  const localStorage = {
    getItem: name => values.get(name) ?? null,
    setItem: (name, value) => values.set(name, value),
    removeItem: name => values.delete(name),
  };
  const indexedDB = {
    open() {
      const open = {};
      queueMicrotask(() => {
        open.result = {
          close() {},
          transaction() {
            const tx = {
              objectStore: () => ({
                get(name) {
                  const request = {};
                  queueMicrotask(() => {
                    request.result = keys.get(name);
                    request.onsuccess();
                    tx.oncomplete();
                  });
                  return request;
                },
                put: (value, name) => keys.set(name, value),
              }),
            };
            return tx;
          },
        };
        open.onsuccess();
      });
      return open;
    },
  };
  for (const [name, value] of Object.entries({ window: new EventTarget(), localStorage, indexedDB })) {
    const original = Object.getOwnPropertyDescriptor(globalThis, name);
    Object.defineProperty(globalThis, name, { value, configurable: true });
    t.after(() => {
      if (original) Object.defineProperty(globalThis, name, original);
      else delete globalThis[name];
    });
  }
  return { values, keys, localStorage, indexedDB };
}

test("reload needs the original wrapping key and rejects tampered records", async t => {
  const { values, keys } = storage(t);
  const peer = await tab();
  assert.equal(await peer.savePair(session), true);
  const first = values.get(record);
  assert.equal(keys.get("local").extractable, false);
  assert.ok(!atob(first).includes(session.key));
  assert.deepEqual(await (await tab()).savedPair(), session);
  assert.equal(await peer.savePair(session), true);
  const second = values.get(record);
  assert.notEqual(first, second, "each save should use a fresh nonce");

  const corrupted = Buffer.from(second, "base64");
  corrupted[12] ^= 1;
  values.set(record, corrupted.toString("base64"));
  assert.equal(await (await tab()).savedPair(), undefined);
  values.set(record, second);
  keys.clear();
  assert.equal(await (await tab()).savedPair(), undefined);
});

test("a replacement during decryption invalidates a pending restore", async t => {
  const { values } = storage(t);
  const peer = await tab();
  assert.ok(await peer.savePair(session));
  const pending = peer.savedPair();
  values.set(record, "replacement");
  assert.equal(await pending, undefined);
  peer.forgetPair();
  assert.equal(values.get(record), "replacement");
});

test("a second tab takes ownership once and the old tab cannot erase its pair", async t => {
  const { values } = storage(t);
  const first = await tab(), second = await tab();
  let firstReleased = 0, secondReleased = 0;
  assert.ok(await first.savePair(session));
  first.claimPair(() => firstReleased++);
  const firstOwner = values.get(owner);
  assert.deepEqual(await second.savedPair(), session);
  second.claimPair(() => secondReleased++);
  assert.notEqual(values.get(owner), firstOwner);
  window.dispatchEvent(new Event("storage"));
  window.dispatchEvent(new Event("pageshow"));
  assert.equal(firstReleased, 1);
  assert.equal(secondReleased, 0);
  first.forgetPair();
  assert.deepEqual(await second.savedPair(), session);
  second.forgetPair();
  window.dispatchEvent(new Event("storage"));
  assert.equal(secondReleased, 0);
  assert.equal(values.size, 0);
});

test("a stale claim cannot displace the owner of a newer pairing", async t => {
  const { values } = storage(t);
  const first = await tab(), second = await tab();
  assert.ok(await first.savePair(session));
  assert.ok(await second.savePair({ key: "b".repeat(64), host: true }));
  second.claimPair(() => assert.fail("new owner was displaced"));
  const current = values.get(owner);
  let released = false;
  first.claimPair(() => { released = true; });
  await Promise.resolve();
  assert.ok(released);
  assert.equal(values.get(owner), current);
});

test("failure to claim storage releases after setup, once", async t => {
  const { localStorage } = storage(t);
  const peer = await tab();
  assert.ok(await peer.savePair(session));
  localStorage.setItem = denied;
  const events = [];
  peer.claimPair(() => events.push("release"));
  events.push("setup");
  await Promise.resolve();
  window.dispatchEvent(new Event("pageshow"));
  assert.deepEqual(events, ["setup", "release"]);
});

test("revoked storage releases an active owner on pageshow", async t => {
  const { localStorage } = storage(t);
  const peer = await tab();
  assert.ok(await peer.savePair(session));
  let released = 0;
  peer.claimPair(() => released++);
  localStorage.getItem = denied;
  window.dispatchEvent(new Event("pageshow"));
  window.dispatchEvent(new Event("storage"));
  assert.equal(released, 1);
});

for (const operation of ["getItem", "removeItem"]) {
  test("forget still detaches the owner when storage denies " + operation, async t => {
    const { localStorage } = storage(t);
    const peer = await tab();
    assert.ok(await peer.savePair(session));
    let released = false;
    peer.claimPair(() => { released = true; });
    localStorage[operation] = denied;
    assert.doesNotThrow(() => peer.forgetPair());
    window.dispatchEvent(new Event("storage"));
    peer.claimPair(() => { released = true; });
    await Promise.resolve();
    assert.equal(released, false);
  });
}

test("unavailable IndexedDB falls back to one-time pairing without storing plaintext", async t => {
  const { indexedDB, values } = storage(t);
  indexedDB.open = denied;
  const peer = await tab();
  assert.equal(await peer.savePair(session), false);
  assert.equal(await peer.savedPair(), undefined);
  peer.claimPair(() => assert.fail("ephemeral session has no stored owner"));
  assert.equal(values.size, 0);
});

test("deliberate disconnect survives reload, stays local to the saved pair, and can be reversed", async t => {
  storage(t);
  const first = await tab();
  assert.ok(await first.savePair(session));
  first.claimPair(()=>{});
  assert.ok(first.setDisconnected(true));
  const next = await tab();
  assert.deepEqual(await next.savedPair(), session);
  assert.ok(next.isDisconnected());
  next.claimPair(()=>{});
  assert.equal(first.setDisconnected(false), false);
  assert.ok(next.setDisconnected(false));
  assert.equal(next.isDisconnected(), false);
  assert.ok(next.setDisconnected(true));
  assert.ok(await next.savePair({...session, key:"d".repeat(64)}));
  assert.equal(next.isDisconnected(), false);
});
