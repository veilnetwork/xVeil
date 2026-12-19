import { conversation } from "../src/chat.js";
import assert from "node:assert/strict";
import test from "node:test";

const peer = "1".repeat(64);
function create(accepted=true) {
  const frames = [];
  const chat = conversation(peer, (_,bytes)=>frames.push(bytes),()=>{},{accepted});
  return {frames,chat,lines:()=>JSON.parse(chat.snapshot()).lines};
}
const file = size=>JSON.stringify({name:"тест.bin",data:Buffer.alloc(size,0xff).toString("base64")});

test("bounded attachments, reorder, duplicates, replay and receipt",()=>{
  for (const size of [1,4000,4001,131072]) {
    const a=create(), b=create();
    assert.ok(a.chat.action(peer,"file",file(size)));
    const [meta,...parts]=a.frames;
    b.chat.receive(meta);
    for(const part of parts.reverse()) {
      b.chat.receive(part);
      b.chat.receive(part);
    }
    assert.equal(b.lines().length,1);
    assert.equal(b.lines()[0].data,JSON.parse(file(size)).data);
    assert.equal(b.frames.length,1);
    a.chat.receive(b.frames[0]);
    assert.ok(a.lines()[0].delivered);
    b.chat.receive(meta);
    assert.equal(b.frames.length,2);
  }
});
test("no unsolicited uploads, oversized data, invalid lengths or unsafe paths",()=>{
  const a=create(), b=create(false);
  for (const size of [0,131073]) assert.equal(a.chat.action(peer,"file",file(size)),false);
  assert.equal(b.chat.action(peer,"file",file(1)),false);
  assert.equal(a.frames.length,0);
  a.chat.action(peer,"file",file(4001).replace("тест.bin","../../escape"));
  for (const frame of a.frames) b.chat.receive(frame);
  assert.deepEqual(b.lines(),[]);
  const c=create();
  c.chat.receive(a.frames[0]);
  c.chat.receive(a.frames[1]);
  const part=JSON.parse(new TextDecoder().decode(a.frames[2]));
  for (const d of ["", "!!","ABCD"]) {
    const b=JSON.stringify({...JSON.parse(part.b),d});
    c.chat.receive(new TextEncoder().encode(JSON.stringify({...part,b})));
  }
  assert.equal(c.frames.length,0);
  assert.deepEqual(c.lines(),[]);
  c.chat.receive(a.frames[2]);
  assert.equal(c.lines()[0].b,"attachment.bin");
});
test("older attachment bytes expire within journal budget",()=>{
  const a=create();
  for(let i=0;i<5;i++) a.chat.action(peer,"file",file(131072));
  assert.equal(a.lines().filter(line=>line.expired).length,3);
  assert.ok(a.chat.snapshot().length<480000);
});

const unpack=bytes=>JSON.parse(new TextDecoder().decode(bytes));
const pack=frame=>new TextEncoder().encode(JSON.stringify(frame));

test("lost inline part or metadata and lost receipt recover without duplicates",async t=>{
  let now=0;
  t.mock.method(performance,"now",()=>now);
  for(const loseMeta of [false,true]){
    const a=create(), b=create();
    a.chat.action(peer,"file",file(8100));
    const [meta,first,,last]=a.frames.splice(0);
    if(!loseMeta) for(const frame of [meta,first,last]) b.chat.receive(frame);
    now+=4000;
    assert.equal(await a.chat.pump(),true);
    b.chat.receive(a.frames.shift());
    const nack=b.frames.shift();
    const missing=loseMeta?[0,1,2]:[1];
    assert.deepEqual(JSON.parse(unpack(nack).b).m,missing);
    a.chat.receive(nack);
    a.chat.receive(nack);
    assert.deepEqual(a.frames.map(f=>JSON.parse(unpack(f).b).i),missing);
    for(const frame of a.frames.splice(0)) b.chat.receive(frame);
    assert.equal(b.lines()[0].data,JSON.parse(file(8100)).data);
    assert.equal(unpack(b.frames.shift()).t,5);
    now+=6000;
    await a.chat.pump();
    b.chat.receive(a.frames.shift());
    a.chat.receive(b.frames.shift());
    assert.equal(b.lines().length,1);
    assert.equal(a.lines()[0].delivered,true);
    a.chat.receive(nack);
    assert.equal(a.frames.length,0);
    assert.equal(a.chat.active(),false);
  }
});

test("only bounded requests during three outstanding probes may resend bytes",async t=>{
  let now=0;
  t.mock.method(performance,"now",()=>now);
  const a=create();
  a.chat.action(peer,"file",file(4001));
  const tid=a.lines()[0].i;
  a.frames.length=0;
  const ask=(m,id=tid)=>a.chat.receive(pack({t:11,b:JSON.stringify({tid:id,m})}));
  ask(null);
  assert.equal(a.frames.length,0);
  for(now of [4000,10000,20000]){
    assert.equal(await a.chat.pump(),true);
    assert.equal(unpack(a.frames.shift()).t,10);
    ask(null,"other");
    for(const m of [[-1],[2],[1,1],[],[0.5],["1"],{}]) ask(m);
    assert.equal(a.frames.length,0);
    ask(null);
    ask(null);
    assert.equal(a.frames.splice(0).length,2);
  }
  now=36000;
  assert.equal(await a.chat.pump(),false);
  ask(null);
  assert.equal(a.frames.length,0);
  assert.equal(a.chat.active(),false);
});
