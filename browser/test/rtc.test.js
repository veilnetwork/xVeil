import test from "node:test";
import assert from "node:assert/strict";
import { rtcKind, parseRtc, splitSdp, assemble } from "../src/rtc-wire.js";
import { conversation } from "../src/chat.js";

const signal = {v:1,id:crypto.randomUUID(),k:"ring",video:false};
const token=crypto.randomUUID();

test("signals only pass through accepted dialogs and never enter saved messages",()=>{
  const output=[],events=[];
  const dialog=conversation("peer",(_,bytes)=>output.push(JSON.parse(new TextDecoder().decode(bytes))),e=>events.push(e));
  const body=JSON.stringify(signal);
  const input=new TextEncoder().encode(JSON.stringify({t:rtcKind,b:body}));
  assert.equal(dialog.action("peer","rtc",body),false);
  dialog.receive(input);
  assert.deepEqual(events,[]);
  dialog.action("peer","request");
  dialog.receive(new TextEncoder().encode(JSON.stringify({t:1,b:"",cr:output[0].cr})));
  const before=dialog.snapshot();
  assert.ok(dialog.action("peer","rtc",body));
  assert.deepEqual(output.at(-1),{t:rtcKind,v:2,b:body});
  dialog.receive(input);
  assert.deepEqual(events.at(-1),{peer:"peer",rtc:{id:signal.id,k:"ring",video:false}});
  assert.equal(dialog.snapshot(),before);
  assert.equal(dialog.action("another","rtc",body),false);
});

test("bounded WebRTC descriptions handle reordering and reject conflicts",()=>{
  const sdp="v=0\r\na=fingerprint:sha-256 TEST\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"+"x".repeat(9000);
  const parts=splitSdp(sdp).map(p=>parseRtc(JSON.stringify({...signal,k:"offer",token,...p})));
  const join=assemble();
  for(const p of parts.slice(1).reverse()) assert.equal(join(p),undefined);
  assert.equal(join(parts[0]),sdp);
  assert.equal(join(parts[0]),undefined);
  const conflict=assemble();
  conflict(parts[0]);
  assert.throws(()=>conflict({...parts[0],data:"AAAA"}));
  assert.throws(()=>splitSdp(sdp.repeat(3)));
  for(const fields of [{v:2},{id:[]},{k:"answer"},{k:"check",token:""},{video:42},
    {k:"offer",token,total:20,part:0,data:"AAAA"},{k:"offer",token,total:1,part:1,data:"AAAA"}])
    assert.equal(parseRtc(JSON.stringify({...signal,...fields})),undefined);
});

import { webCalls } from "../src/web-calls.js";

test("a route probe is silent and leaves the next real call free",()=>{
  const output=[];
  const calls=webCalls((_,m)=>output.push(m));
  try {
    const probe=parseRtc(JSON.stringify({...signal,probe:true}));
    calls.receive("peer",probe);
    assert.equal(output[0].k,"check");
    calls.receive("peer",{id:probe.id,k:"live",token:output[0].token});
    calls.receive("peer",{...signal,id:crypto.randomUUID()});
    calls.receive("peer",probe);
    assert.deepEqual(output.map(m=>m.k),["check","check"]);
    assert.notEqual(output[0].id,output[1].id);
  } finally {calls.reset();}
});

test("another answering device dismisses the pending challenge without a hangup",()=>{
  const output=[];
  const calls=webCalls((_,m)=>output.push(m));
  try {
    calls.receive("peer",signal);
    assert.equal(output[0].k,"check");
    calls.receive("peer",{...signal,k:"offer",token});
    calls.receive("peer",signal);
    assert.deepEqual(output.map(m=>m.k),["check","check"]);
    assert.notEqual(output[0].token,output[1].token);
    assert.equal(parseRtc(JSON.stringify({...signal,k:"end",token})).token,token);
  } finally {calls.reset();}
});
