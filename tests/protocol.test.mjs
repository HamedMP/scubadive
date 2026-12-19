import { test } from "node:test";
import assert from "node:assert/strict";
import { readRequest, readReply, readSignal, readSession } from "../web/transport/protocol.ts";

const key = "ab".repeat(32);
const nonce = key.slice(0,32);
const base = {id: 1, key};
const audio = { ...base, path:"/audio", turn:Date.now(), seq:1, audio:"/".repeat(5120) };

for (const command of [
  { path:"/pair", code:"001234" }, { path:"/start", turn:1 }, { path:"/mute", turn:1 }, { path:"/disconnect", turn:2 },
  { path:"/test-start", turn:3 }, { path:"/skydive/mute", turn:4 },
  { path:"/ping" }, { path:"/frame" }, { path:"/end" }, { path:"/skydive/open" },
  { path:"/skydive/stop" }, { path:"/skydive/input-mac" }, { path:"/skydive/input-phone" }, audio,
]) {
  test(command.path+" accepts the native payload and drops unrelated fields",()=>{
    const expected = { ...base, ...command };
    assert.deepEqual(readRequest({...expected, method:"PUT", url:"other", headers:{}, unused:1}),expected);
  });
}

test("untrusted request fields cannot select arbitrary routes or invalid turns",()=>{
  for (const bad of [null, [], 1, "hello", {},
    ...[0, -1, 2**32, 1.1, "1"].map(id=>({...audio,id})),
    ...[0, -1, 1.5, 2**53, true].flatMap(n=>[{...audio,turn:n},{...audio,seq:n}]),
    ...["/test-start","/skydive/mute"].map(path=>({...base,path})),
    ...["/approve","/admin","/start?foo","/mute/","https://example.com/","/skydive/launch","/skydive/input-usb","/local-input"].map(path=>({...audio,path})),
    ...["1"," 123456",123456,"1234567","a12345"].map(code=>({...base,path:"/pair",code})),
    ...[key.slice(1),key+"a","0".repeat(63)+"x",null].map(key=>({...audio,key})),
    ...[" ", "1".repeat(5119), ".".repeat(5120), "0".repeat(5121), null].map(s=>({...audio,audio:s})),
  ]) assert.throws(()=>readRequest(bad));
});

test("replies preserve session capabilities and distinguish unsolicited events",()=>{
  const session={key, screen:true, skydive:false, canShare:true};
  const reply={id:1,status:200,session,skydive:false};
  assert.deepEqual(readReply(reply), reply);
  assert.equal(readReply({...reply,voiceTools:true}).voiceTools, true);
  assert.throws(()=>readReply({...reply,voiceTools:"on"}));
  assert.equal(readReply({...reply,input:true}).input, true);
  assert.throws(()=>readReply({...reply,input:"on"}));
  assert.deepEqual(readReply({screen:false}), {screen:false});
  assert.deepEqual(readReply({unpaired:true}), {unpaired:true});
  assert.equal(readReply({id:0xffffffff,status:204}).status,204);
  for (const invalid of [{...session,screen:"yes"},{...session,canShare:0},{...session,skydive:"no"},{...session,key:1}]) {
    assert.throws(()=>readSession(invalid));
    assert.throws(()=>readReply({...reply,session:invalid}));
  }
  for(const bad of [{id:1,unpaired:true},{screen:1},{id:1,status:600},{id:1,status:199},{id:0,status:200}])
    assert.throws(()=>readReply(bad));
});

test("signal decoding handles both incremental and legacy negotiation",()=>{
  const echo = "23".repeat(16);
  const sdp = "v=0";
  for(const entry of [{type:"hello",nonce},{type:"offer",nonce,echo,sdp},{type:"answer",sdp,echo}]) {
    assert.deepEqual(readSignal(entry),{...entry,trickle:false});
    assert.deepEqual(readSignal({...entry,trickle:true}),{...entry,trickle:true});
  }
  const ice={type:"ice",echo,candidate:{candidate:"candidate:1",sdpMid:"0",sdpMLineIndex:0}};
  assert.deepEqual(readSignal(ice),ice);
  for (const bad of [{type:"hello",nonce:"bad"},{type:"offer",echo,sdp},{type:"answer",echo:123,sdp},
    {...ice,echo:"old"},{...ice,candidate:null},{...ice,candidate:{candidate:"x",sdpMLineIndex:1}}])
    assert.throws(()=>readSignal(bad));
});

test("Live offers strip all authority and only pass bounded SDP and hint", () => {
  const clean = {sdp:"v=0\r\n",hint:"receipts"};
  const request = {...base, path:"/live", live:clean};
  assert.deepEqual(readRequest({...request,live:{...clean,tools:["other"],key:"ignored"}}),request);
  for (const live of [null, {}, {...clean, hint:"é".repeat(151)}, {...clean,sdp:"v=0"+"x".repeat(24576)}])
    assert.throws(()=>readRequest({...request,live}));
});

test("signed Live offers retain the complete proof and no caller-supplied privileges", () => {
  const clean = {sdp:"v=0\r\n", hint:"", ts:"1797600000", mac:"a3".repeat(32)};
  const request = {...base, path:"/live", live:clean};
  assert.deepEqual(readRequest({...request,live:{...clean,trusted:true,approved:true,disconnect:true}}),request);
  for (const fields of [
    {mac:undefined}, {ts:undefined}, {ts:1797600000}, {ts:"1797600000\n"}, {ts:"12345"},
    {mac:null}, {mac:"F".repeat(64)}, {mac:"a".repeat(63)}, {mac:key+"a"}
  ]) assert.throws(()=>readRequest({...request, live:{...clean,...fields}}));
});

test("Mac control is an explicit signed mode and accepts only bounded review commands",()=>{
  const signed = {sdp:"v=0",hint:"",ts:"1797600000",mac:key,mode:"mac"};
  const request = {...base,path:"/live",live:signed};
  assert.deepEqual(readRequest(request), request);
  const handsFree = {...request, live:{...signed,mode:"macHandsFree"}};
  assert.deepEqual(readRequest(handsFree),handsFree);
  assert.throws(()=>readRequest({...handsFree,live:{...handsFree.live,mac:undefined}}));
  for(const args of [{ts:undefined,mac:undefined},{mode:"other"},{mode:true},{mode:null}])
    assert.throws(()=>readRequest({...request,live:{...signed,...args}}));
  const decision={...base,path:"/live/decision",nonce,approved:false};
  assert.deepEqual(readRequest({...decision,actions:["replace"]}),decision);
  for(const approved of ["true",0,1,null,undefined]) assert.throws(()=>readRequest({...decision,approved}));
  for(const path of ["/live/preview","/live/decision"]) {
    for(const nonce of [null,undefined,1234,"short","a".repeat(129),key+"/"])
      assert.throws(()=>readRequest({...decision,path,nonce}));
  }
  for(const path of ["/live/trust","/live/approve","/live/review?data","/live/execute"])
    assert.throws(()=>readRequest({...base,path}));
});
