import {test} from "node:test";
import assert from "node:assert/strict";
import {build} from "esbuild";

// Use the real host and message parser with synthetic channels, no SDP or network.
async function relay() {
  const bundle = await build({
    entryPoints:["web/transport/index.ts"], bundle:true, format:"esm", write:false,
    plugins:[{name:"synthetic-rtc", setup(builder) {
      builder.onLoad({filter:/[/\\]rtc\.ts$/},()=>({
        contents:"export const createLink = callbacks => {captured = callbacks; return {rotate(){},close(){}}}"
      }));
    }}],
    banner:{js:"export let captured; const document = {getElementById: () => ({})};"}
  });
  const mod = await import("data:text/javascript;base64,"+Buffer.from(bundle.outputFiles[0].contents).toString("base64"));
  return {hostBridge(...args) { mod.hostBridge(...args); return mod.captured; }};
}

const invite = "ab".repeat(32);
const key = "ef".repeat(32);
const live = {sdp:"v=0\r\n",hint:"",ts:"1797600000",mac:"cd".repeat(32)};
function connect(host) {
  const replies=[];
  const channel={readyState:"open",send(data){replies.push(JSON.parse(data))}};
  const images=[];
  host.onOpen(channel,{bufferedAmount:0, send(data){images.push(data)}});
  return {replies, images, request:(id,fields={})=>channel.onmessage({data:JSON.stringify({id,key,path:"/live",live,...fields})})};
}

test("only a paired native relay can request a Live exchange",async t=>{
  const {hostBridge}=await relay();
  const delivered=[], offers=[];
  const host=hostBridge(invite, async path=>{
    delivered.push(path);
    return Response.json({key,screen:false});
  },undefined,false,async offer=>{offers.push(offer);return "v=0 answer"});
  t.after(()=>host.onClose());
  const {replies,request}=connect(host);
  await request(1,{key:invite});
  await request(2,{key:invite,path:"/pair",code:"000001"});
  await request(3,{key:invite});
  await request(4,{key:"ff".repeat(32)});
  await request(5,{live:{...live,mac:null}});
  assert.deepEqual(offers,[]);
  await request(6,{live:{...live,trusted:true,disconnect:true}});
  assert.deepEqual(offers,[live]);
  assert.deepEqual(delivered,["/pair"]);
  assert.deepEqual(replies.map(r=>r.id),[2,6]);
  assert.deepEqual(replies[1],{id:6,status:200,live:{sdp:"v=0 answer"}});

  const browser=hostBridge(key, async path=>delivered.push(path),undefined,true);
  t.after(()=>browser.onClose());
  const ordinary=connect(browser);
  await ordinary.request(7);
  assert.deepEqual(ordinary.replies,[{id:7,status:403}]);
  assert.deepEqual(delivered,["/pair"]);
});

for (const path of ["/disconnect","/end","connection loss"]) {
  test("native relay discards pending Live answers on "+path,async t=>{
    const {hostBridge}=await relay();
    const pending=Promise.withResolvers();
    let calls=0,stops=0;
    const host=hostBridge(key,async ()=>new Response(null,{status:204}),()=>stops++,true,
      ()=>{calls++;return pending.promise});
    t.after(()=>host.onClose());
    const {request,replies}=connect(host);
    const first=request(1);
    await request(2);
    assert.deepEqual(replies,[{id:2,status:403}]);
    if(path==="connection loss")host.onClose();
    else await request(3,{path,turn:1});
    assert.equal(stops,1);
    pending.resolve("v=0 answer");
    await first;
    await request(4);
    assert.equal(calls,1);
    assert.ok(!replies.some(r=>r.live));
  });
}

const mac = {...live,mode:"mac"};
const review = {nonce:"dbd9a83b-492e-452a-b497-dd5a1811ffb1",text:"Allow once?\n1. Click",preview:true};
const preview = {path:"/live/preview",nonce:review.nonce};
const approve = {path:"/live/decision",nonce:review.nonce,approved:true};
const jpeg = "/9j/2Q==";

test("Hands-free offers reach Mac authorization unchanged and still require an active session",async t=>{
  const {hostBridge}=await relay();
  const offer={...mac,mode:"macHandsFree"};
  const native=[];
  const host=hostBridge(key,async()=>assert.fail(),undefined,true,async value=>{
    assert.deepEqual(value,offer);
    return "v=0 answer";
  },async command=>{native.push(command);return {status:204}});
  t.after(()=>host.onClose());
  const {request}=connect(host);
  await request(1,{live:offer});
  await request(2,{path:"/live/end"});
  await request(3,{path:"/live/frame"});
  assert.deepEqual(native,[{path:"/live/end"}]);
});

test("Mac review, preview and decision stay on the originating authenticated channel",async t=>{
  const {hostBridge}=await relay();
  const native=[], http=[];
  const host=hostBridge(key, async path=>http.push(path),undefined,true,async ()=>"v=0 answer", async command=>{
    native.push(command);
    if(command.path==="/live/review")return {status:200,review:{...review,ignored:true}};
    if(command.path==="/live/preview" || command.path==="/live/frame")return {status:200,jpeg};
    return {status:204};
  });
  t.after(()=>host.onClose());
  const {request,replies,images}=connect(host);
  await request(1,{path:"/live/review"});
  await request(2); // Voice-only offer.
  await request(3,{path:"/live/frame"});
  await request(4,{live:mac});
  await request(5,{path:"/live/review",key:invite});
  assert.deepEqual(native,[]);
  await request(6,{path:"/live/review"});
  assert.deepEqual(replies.at(-1),{id:6,status:200,review});
  await request(7,{...preview,nonce:"a".repeat(32)});
  await request(8,approve);
  assert.deepEqual(native,[{path:"/live/review"}]);
  await request(9,{path:"/live/frame"});
  await request(10,approve); // Regular frames cannot substitute for the annotated preview.
  assert.equal(replies.at(-1).status,409);
  await request(11,preview);
  assert.deepEqual(images.map(image=>new DataView(image.buffer).getUint32(0)),[9,11]);
  assert.deepEqual(images[1].slice(8),Uint8Array.of(255,216,255,217));
  await request(12,{...approve,actions:"untrusted"});
  assert.deepEqual(replies.at(-1),{id:12,status:204});
  await request(13,approve);
  assert.equal(replies.at(-1).status,409);
  assert.deepEqual(native,[{path:"/live/review"},{path:"/live/frame"},preview,approve]);
  host.onClose();
  const next=connect(host);
  await next.request(14,{path:"/live/review"});
  assert.equal(next.replies.at(-1).status,403);
  assert.deepEqual(http,[]);
});

test("Mac review can be declined without an image, and ending fences late frames",async t=>{
  const {hostBridge}=await relay();
  const pending=Promise.withResolvers();
  let next;
  const host=hostBridge(key,undefined,undefined,true,async ()=>"v=0 answer", async command=>{
    if(command.path==="/live/frame")return pending.promise;
    if(command.path==="/live/review")return {status:200,review:next};
    return {status:204};
  });
  t.after(()=>host.onClose());
  const {request,replies,images}=connect(host);
  await request(1,{live:mac});
  await request(2,{path:"/live/review"});
  assert.deepEqual(replies.at(-1),{id:2,status:200});
  next={...review,text:"a".repeat(8193)};
  await request(3,{path:"/live/review"});
  assert.equal(replies.at(-1).status,503);
  next=review;
  await request(4,{path:"/live/review"});
  await request(5,{...approve,approved:false});
  assert.equal(replies.at(-1).status,204);
  const frame=request(6,{path:"/live/frame"});
  await request(7,{path:"/live/end"});
  pending.resolve({status:200,jpeg});
  await frame;
  assert.deepEqual(images,[]);
  await request(8,{path:"/live/frame"});
  assert.equal(replies.at(-1).status,403);
});

test("failed Mac authorization and expired sessions cannot expose screenshots",async t=>{
  const {hostBridge}=await relay();
  let permitted=false, native=0;
  const host=hostBridge(key,undefined,undefined,true,async ()=>permitted?"v=0 answer":"",async ()=>{
    native++;
    return {status:410,jpeg};
  });
  t.after(()=>host.onClose());
  const {request,replies,images}=connect(host);
  await request(1,{live:mac});
  await request(2,{path:"/live/frame"});
  assert.equal(native,0);
  permitted=true;
  await request(3,{live:mac});
  await request(4,{path:"/live/frame"});
  await request(5,{path:"/live/frame"});
  assert.equal(native,1);
  assert.deepEqual(replies.map(msg=>msg.status),[403,403,200,410,403]);
  assert.deepEqual(images,[]);
});

const canvasID = "98A865F0-C1BE-403D-93DD-530E172469B6";
const mark = {kind:"arrow",color:"teal",x:100,y:60,x2:0,y2:0,label:""};
const canvas = {title:"Plan",text:"One\nTwo",style:"checklist",items:["Check"],drawing:[mark]};

async function reviewPolls(t) {
  const {hostBridge}=await relay();
  let next, id=1;
  const host=hostBridge(key,undefined,undefined,true,async ()=>"v=0 answer",async ()=>({status:200,...next}));
  t.after(()=>host.onClose());
  const {request,replies}=connect(host);
  await request(id,{live:mac});
  return async fields=>{
    next=fields;
    await request(++id,{path:"/live/review"});
    const {id:received,...result}=replies.at(-1);
    assert.equal(received,id);
    return result;
  };
}

test("Mac polls relay only known review labels and inert canvas fields", async t=>{
  const poll=await reviewPolls(t);
  const action={...review,approve:"Allow once"};
  const result=await poll({review:{...action,approved:true},canvasID,
    canvas:{...canvas,drawing:[{...mark,url:"hidden"}],secret:"hidden"},jpeg});
  assert.deepEqual(result,{status:200,review:action,canvasID,canvas});
  assert.deepEqual(await poll({review:{...review,approve:"Decline"}}),{status:200,review});
  assert.deepEqual(await poll({canvasID,canvas}),{status:200,canvasID,canvas});
  assert.deepEqual(await poll({}),{status:200});
});

test("Canvas polls acknowledge only a received UUID and distinguish omission from Trash",async t=>{
  const {hostBridge}=await relay();
  const native=[];
  let page={canvasID,canvas};
  const host=hostBridge(key,undefined,undefined,true,async ()=>"v=0 answer",async command=>{
    native.push(command);
    if (!page) return {status:200,review,canvasCleared:true};
    return command.knownCanvasID===page.canvasID ? {status:200} : {status:200,...page};
  });
  t.after(()=>host.onClose());
  const {request,replies}=connect(host);
  await request(1,{live:mac});
  const path="/live/review";
  await request(2,{path});
  assert.deepEqual(replies.at(-1),{id:2,status:200,canvasID,canvas});
  await request(3,{path,knownCanvasID:canvasID,canvasCleared:true});
  assert.deepEqual(native.at(-1),{path,knownCanvasID:canvasID});
  assert.deepEqual(replies.at(-1),{id:3,status:200});
  // An old client, a fresh view or a missing acknowledgement still gets the full page.
  await request(4,{path});
  assert.deepEqual(replies.at(-1),{id:4,status:200,canvasID,canvas});
  await request(5,{path,knownCanvasID:"invalid"});
  assert.deepEqual(native.at(-1),{path});
  assert.deepEqual(replies.at(-1),{id:5,status:200,canvasID,canvas});
  page={canvasID:review.nonce,canvas:{...canvas,text:"More layers"}};
  await request(6,{path,knownCanvasID:canvasID});
  assert.deepEqual(replies.at(-1),{id:6,status:200,...page});
  page=undefined;
  await request(7,{path,knownCanvasID:review.nonce});
  assert.deepEqual(replies.at(-1),{id:7,status:200,review,canvasCleared:true});
  await request(8,{path});
  assert.deepEqual(replies.at(-1),{id:8,status:200,review});
});

test("Canvas mirrors a green tree with layered fills, curves and stroke widths",async t=>{
  const poll=await reviewPolls(t);
  const trunk={kind:"box",x:47,y:30,x2:53,y2:56,label:"",color:"none",fill:"#974",width:0,d:""};
  const crown={kind:"path",x:0,y:0,x2:0,y2:0,label:"",color:"#155A32",fill:"green",width:0.6,
    d:"M 30,36 C 19 24, 42 17, 50 4 Q 57 16 70 36 Z"};
  const document={...canvas, drawing:[trunk,crown,{...mark,color:"LimeGreen",width:10}]};
  assert.deepEqual(await poll({canvasID,canvas:document}),{status:200,canvasID,canvas:document});
  const many={...canvas,drawing:Array(96).fill(mark)};
  assert.deepEqual(await poll({canvasID,canvas:many}),{status:200,canvasID,canvas:many});
  for (const change of [{d:"M0 0<script/>"},{d:"M0 0L1 1"+" ".repeat(4090)},{d:"M0 0\u0000"},
    {d:""},{label:"extra"},{d:123},{fill:"url(image)"},{color:"#abcd"},{color:"#XX9988"},
    {fill:""},{width:-1},{width:10.01},{width:"1"},{width:null}]) {
    const invalid={...canvas,drawing:[{...crown,...change}]};
    assert.deepEqual(await poll({canvasID,canvas:invalid}),{status:503});
    assert.deepEqual(await poll({canvasID,canvas:invalid,review}),{status:200,review});
  }
});

test("Mac polls enforce native document bounds without dropping valid decisions",async t=>{
  const poll=await reviewPolls(t);
  const invalid=[
    {title:" "},{text:"é".repeat(4097)},{items:[""]},{items:Array(25).fill("a")},
    {items:Array(24).fill("a".repeat(640)),text:"a".repeat(2048)},
    {style:"script"},{text:"",items:[],drawing:[]},{title:"abc\u202ed"},{drawing:Array(97).fill(mark)},
    ...[{x:true},{x:1.2},{y:61},{x2:-1},{x2:100,y2:60},{kind:"path"},{kind:"box"},
        {color:"unknown"},{d:"M0 0L5 6"},{label:"bad"},{kind:"label",x:0,y:0,x2:1,y2:1}]
      .map(change=>({drawing:[{...mark,...change}]}))
  ];
  for (const change of invalid) {
    assert.deepEqual(await poll({canvasID,canvas:{...canvas,...change}}),{status:503});
  }
  for(const change of [{canvas},{canvasID},{canvas,canvasID:"not-a-uuid"}])
    assert.deepEqual(await poll(change),{status:503});
  assert.deepEqual(await poll({review,canvasID,canvas:{...canvas,style:"invalid"}}),{status:200,review});
});

test("escaped review and canvas share one iPhone message budget, with priority for review",async t=>{
  const poll=await reviewPolls(t);
  const largeReview={...review,text:'"'.repeat(8192)};
  const largeCanvas={...canvas,text:'"'.repeat(7800)};
  assert.deepEqual(await poll({review:largeReview,canvasID,canvas:largeCanvas}),{status:200,review:largeReview});
  assert.deepEqual(await poll({canvasID,canvas:largeCanvas}),{status:200,canvasID,canvas:largeCanvas});
});

test("paired workspace switches require current permission and never send a paused frame", async t=>{
  const {hostBridge}=await relay();
  let workspaceID=review.nonce,away=false,canSwitch=false;
  const host=hostBridge(key,undefined,undefined,true,async ()=>"v=0 answer",async command=>{
    if(command.path==="/live/review")return {status:200,workspaceID,away,canSwitch};
    if(command.path==="/live/workspace"){
      away=command.away;
      workspaceID=crypto.randomUUID();
      return {status:204};
    }
    if(command.path==="/live/frame" && away)return {status:204};
    throw Error("Unexpected request");
  });
  t.after(()=>host.onClose());
  const {request,replies,images}=connect(host);
  await request(1,{live:mac});
  const move={path:"/live/workspace",workspaceID,away:true};
  await request(2,{path:"/live/review"});
  await request(3,move);
  assert.equal(replies.at(-1).status,409);
  canSwitch=true;
  await request(4,{path:"/live/review"});
  await request(5,move);
  assert.equal(replies.at(-1).status,204);
  await request(6,{path:"/live/frame"});
  assert.deepEqual(replies.at(-1),{id:6,status:204});
  assert.equal(images.length,0);
  await request(7,{path:"/live/review"});
  assert.deepEqual(replies.at(-1),{id:7,status:200,workspaceID,away:true,canSwitch:true});
  await request(8,move);
  assert.equal(replies.at(-1).status,409);
  await request(9,{...move,workspaceID,away:false});
  assert.equal(replies.at(-1).status,204);
  assert.equal(away,false);
});

test("Live answer fits the phone's encoded body limit, including escaping and UTF-8", async t=>{
  const {hostBridge}=await relay();
  let sdp;
  const host=hostBridge(key,undefined,undefined,true,async ()=>sdp,async ()=>({status:204}));
  t.after(()=>host.onClose());
  const {request,replies}=connect(host);
  const exact="v=0\r\n"+"/".repeat(24559);
  assert.equal(Buffer.byteLength(JSON.stringify({sdp:exact})),24576);
  for (const over of [exact+"x", exact+"xx", "v=0"+"\r\n".repeat(40)+"x".repeat(24477),
    "v=0"+"é".repeat(12300), "v=0"+'"'.repeat(12300)]) {
    sdp=over;
    await request(1,{live:mac});
    assert.deepEqual(replies.at(-1),{id:1,status:503});
  }
  // An oversized answer must not leave the relay attached to a phantom call.
  sdp=exact;
  await request(2,{live:mac});
  assert.equal(replies.at(-1).live.sdp,exact);
});

for (const stage of ["capture","send"]) {
  test("workspace move invalidates a delayed frame during "+stage, async t=>{
    const {hostBridge}=await relay();
    const waiting=Promise.withResolvers(), resume=Promise.withResolvers();
    const workspaceID=review.nonce;
    let busy=true, away=false;
    const host=hostBridge(key,undefined,undefined,true,async ()=>"v=0 answer", async command=>{
      if(command.path==="/live/review")return {status:200,workspaceID,away,canSwitch:true};
      if(command.path==="/live/workspace"){away=command.away;return {status:204};}
      if(command.path==="/live/frame"){
        if(stage==="capture" && busy){waiting.resolve(); await resume.promise;}
        return {status:200,jpeg};
      }
      throw Error("Unexpected request");
    });
    t.after(()=>host.onClose());
    const replies=[],images=[];
    const channel={readyState:"open",send(data){replies.push(JSON.parse(data))}};
    host.onOpen(channel,{
      get bufferedAmount(){waiting.resolve();return busy?65000:0;},
      send(bytes){images.push(bytes)}
    });
    const send=(id,path,extra={})=>channel.onmessage({data:JSON.stringify({id,key,path,...extra})});
    await send(1,"/live",{live:mac});
    await send(2,"/live/review");
    const frame=send(3,"/live/frame");
    await waiting.promise;
    await send(4,"/live/workspace",{workspaceID,away:true});
    assert.deepEqual(replies.at(-1),{id:4,status:204});
    busy=false;
    resume.resolve();
    await frame;
    assert.deepEqual(replies.at(-1),{id:3,status:204});
    assert.equal(images.length,0);
    await send(5,"/live/review");
    await send(6,"/live/workspace",{workspaceID,away:false});
    await send(7,"/live/frame");
    assert.equal(images.length,1);
  });
}
