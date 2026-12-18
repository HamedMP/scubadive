import { test } from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { consume, live } from "../cloud/live.js";

const url = "https://scubadive.dev/api/live";
const invite = "ab".repeat(32);
const hash = text => createHash("sha256").update(text).digest("hex");
const now = () => Math.floor(Date.now() / 1000);
const valid = () => JSON.stringify({[hash(invite)]: now() + 300});
const fingerprint = Array(32).fill("AF").join(":");
const offer = [
  "v=0", "o=- 123 2 IN IP4 127.0.0.1", "s=-", "t=0 0", "a=group:BUNDLE 0 1",
  "m=audio 9 UDP/TLS/RTP/SAVPF 111", "a=mid:0", "a=rtpmap:111 opus/48000/2",
  "a=ice-ufrag:test", "a=ice-pwd:synthetic-test-password", "a=setup:actpass",
  "a=fingerprint:sha-256 " + fingerprint,
  "m=application 9 UDP/DTLS/SCTP webrtc-datachannel", "a=mid:1", "a=sctp-port:5000", "",
].join("\r\n");
const answer = offer.replace("actpass", "passive");
const body = {sdp:offer, hint:""};
function request(data = body, headers = {}, target = url) {
  return new Request(target, {
    method:"POST",
    headers:{
      "Content-Type":"application/json", "CF-Connecting-IP":"192.0.2.1",
      Authorization:"Bearer " + invite, ...headers,
    },
    body: typeof data === "string" ? data : JSON.stringify(data),
  });
}

function setup() {
  const calls = [], limits = [], spent = new Set(), confirmed = new Set();
  const env = {
    LIVE_INVITES:valid(), OPENAI_API_KEY:"fake-project-credential",
    LIVE_LIMIT:{limit: async ({key}) => {
      limits.push(key);
      return {success:true};
    }},
    LIVE_CLAIMS:{
      idFromName: id => id,
      get(id) {
        // A fresh object on every lookup, with only durable state shared.
        const storage = {
          transactionSync: fn => fn(),
          kv:{
            get: key => spent.has(id + key) || undefined,
            put: key => spent.add(id + key),
          },
          async sync() {
            await new Promise(resolve => setImmediate(resolve));
            confirmed.add(id);
          },
        };
        return {consume: expiry => consume(storage, expiry)};
      },
    },
  };
  async function post(target, options) {
    calls.push({target, options, durable:confirmed.size});
    return Response.json({
      session:{id:"do-not-expose"}, transport:{type:"webrtc", sdp:answer}, extra:"private",
    }, {status:201});
  }
  return {calls, limits, spent, confirmed, env, post, run: req => live(req, env, post)};
}

async function denied(response, status) {
  assert.equal(response.status, status);
  assert.equal(response.headers.get("Cache-Control"), "no-store");
  assert.deepEqual(await response.json(), {error:"Live session unavailable."});
}

test("fixed session creation only returns the answer and spends the invite before fetch", async () => {
  const {run, calls, limits, confirmed} = setup();
  const hint = 'Inbox "shelf" • section 4';
  const video = offer + "m=video 9 UDP/TLS/RTP/SAVPF 102\r\na=rtpmap:102 H264/90000\r\n";
  const response = await run(request({sdp:video, hint}, {
    Origin:"https://scubadive.dev", "Content-Type":"application/json; charset=utf-8",
  }));
  assert.equal(response.status, 200);
  assert.equal(response.headers.get("Cache-Control"), "no-store");
  assert.deepEqual(await response.json(), {sdp:answer});
  assert.deepEqual(limits, ["192.0.2.1"]);
  assert.deepEqual([...confirmed], [hash(invite)]);
  assert.equal(calls.length, 1);
  const [{target, options, durable}] = calls;
  assert.equal(durable, 1);
  assert.equal(target, "https://api.openai.com/v1/live/sessions");
  assert.equal(options.method, "POST");
  assert.equal(options.redirect, "error");
  assert.ok(options.signal instanceof AbortSignal);
  assert.deepEqual(options.headers, {Authorization:"Bearer fake-project-credential", "Content-Type":"application/json"});
  const {session, transport} = JSON.parse(options.body);
  assert.deepEqual(transport, {type:"webrtc", sdp:video});
  assert.equal(session.store, false);
  assert.deepEqual(session.client, {data_channel:{allowed_client_events:["session.close"]}});
  assert.equal(session.model, "gpt-live-1.2");
  assert.equal(session.delegation.type, "responses");
  assert.equal(session.delegation.responses.model, "gpt-6-luna");
  assert.equal(session.delegation.responses.max_output_tokens, 512);
  assert.deepEqual(session.delegation.responses.tools, []);
  assert.ok(session.instructions.includes(JSON.stringify(hint)));
  assert.ok(!options.body.includes(invite));
});

test("concurrent claims from different IPs, case variants and later retries only create one session", async () => {
  const {env, run, calls} = setup();
  const requests = Array.from({length:20}, (_, i) => request(body, {
    "CF-Connecting-IP":"192.0.2." + i, Authorization:"Bearer " + (i % 2 ? invite.toUpperCase() : invite),
  }));
  const responses = await Promise.all(requests.map(run));
  assert.equal(responses.filter(r => r.status === 200).length, 1);
  assert.equal(responses.filter(r => r.status === 401).length, 19);
  env.LIVE_INVITES = JSON.stringify({[hash(invite)]:now()+600});
  await denied(await run(request()), 401);
  assert.equal(calls.length, 1);
});

test("disabled or malformed settings, missing bindings, bad credentials and expired invites fail closed", async () => {
  const {calls, spent, env, run} = setup();
  for (const [field, value] of [
    ["OPENAI_API_KEY", undefined], ["OPENAI_API_KEY","  "], ["LIVE_INVITES",undefined],
    ["LIVE_INVITES","{"], ["LIVE_INVITES","[]"], ["LIVE_INVITES","{}"],
    ["LIVE_LIMIT",null], ["LIVE_CLAIMS",null],
  ]) {
    const original = env[field];
    env[field] = value;
    await denied(await run(request()), 503);
    env[field] = original;
  }
  for (const token of ["","Basic invalid","Bearer short","Bearer "+"a".repeat(64)]) {
    await denied(await run(request(body,{Authorization:token})),401);
  }
  for (const expiry of [now()-5, now(), now()+90000, "tomorrow", now()+0.5]) {
    env.LIVE_INVITES = JSON.stringify({[hash(invite)]:expiry});
    await denied(await run(request()), 401);
  }
  assert.equal(calls.length + spent.size, 0);
});

test("reject cross-origin, wrong method, query parameters, oversized or malformed offers before consumption", async () => {
  const {run, calls, spent} = setup();
  await denied(await run(new Request(url)),405);
  await denied(await run(request(body,{Origin:"https://example.org"})),403);
  await denied(await run(request(body,{},url+"?debug=1")),403);
  await denied(await run(request(body,{"Content-Type":"text/plain"})),415);
  await denied(await run(request(body,{"Content-Encoding":"gzip"})),415);
  await denied(await run(request("a".repeat(24577))),413);
  await denied(await run(request(body,{"Content-Length":"24577"})),413);
  for (const input of ["[", null, {}, {sdp:offer}, {...body,session:{}}, {...body,model:"override"},
    {...body,hint:"é".repeat(151)}, {...body,hint:"one\ntwo"}, {...body,hint:true},
    {...body,sdp:answer}, {...body,sdp:offer.replace("m=audio","m=video")},
    {...body,sdp:"v=0"}, {...body,sdp:offer+"a=invalid\0"}]) {
    await denied(await run(request(input)),400);
  }
  assert.equal(calls.length + spent.size,0);
  assert.equal((await run(request({...body,hint:"é".repeat(150)}))).status,200);
});

test("IP limiter and claim errors prevent any session creation", async () => {
  const {env, run, calls} = setup();
  env.LIVE_LIMIT.limit = async () => ({success:false});
  await denied(await run(request()),429);
  env.LIVE_LIMIT.limit = async () => ({success:true});
  env.LIVE_CLAIMS.get = () => ({consume:async () => { throw Error("private diagnostic"); }});
  await denied(await run(request()),503);
  assert.equal(calls.length,0);
});

test("upstream failures never expose details, retry or refund the invite", async () => {
  for (const upstream of [
    () => { throw Error("private diagnostic"); },
    () => { throw new DOMException("timeout","TimeoutError"); },
    () => Response.redirect("https://example.org/"),
    () => new Response("private diagnostic",{status:401}),
    () => new Response("a".repeat(131073)),
    () => Response.json({transport:{type:"webrtc",sdp:offer}}),
    () => Response.json({transport:{type:"webrtc",sdp:"invalid"}}),
    () => Response.json({transport:{type:"other",sdp:answer}}),
  ]) {
    const {env,run,calls} = setup();
    await denied(await live(request(),env,upstream),502);
    await denied(await run(request()),401);
    assert.equal(calls.length,0);
  }
});
