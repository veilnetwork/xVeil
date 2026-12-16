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
