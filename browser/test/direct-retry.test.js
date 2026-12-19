import assert from "node:assert/strict";
import test from "node:test";
import { conversation } from "../src/chat.js";
import { directRetries } from "../src/direct-retry.js";

test("retry keeps the original text ID, body and timestamp, even after losing its receipt", () => {
  const packets = [], replies = [];
  const make = saved => conversation("recipient", (_, bytes)=>packets.push(bytes), ()=>{}, saved);
  const sender = make({accepted:true});
  const receiver = conversation("sender", (_, bytes)=>replies.push(bytes), ()=>{}, {accepted:true});
  assert.ok(sender.action("recipient","message","hello"));
  const id = sender.lastTextId();
  const queue = directRetries(()=>0);
  queue.track("recipient",id);
  assert.ok(receiver.receive(packets[0]));
  const restored = make(JSON.parse(sender.snapshot()));
  assert.ok(restored.retryText(id));
  assert.deepEqual(packets[1],packets[0]);
  assert.equal(receiver.receive(packets[1]),false);
  assert.equal(JSON.parse(receiver.snapshot()).lines.length,1);
  assert.equal(replies.length,2);
  restored.receive(replies[1]);
  queue.reconcile("other",restored);
  assert.equal(queue.size,1);
  queue.reconcile("recipient",restored);
  assert.equal(queue.size,0);
  assert.equal(restored.retryText(id),false);
  assert.equal(receiver.retryText(id),false);
  assert.equal(packets.length,2);
});

test("text retries expire, yield to other dialogs and stop after three attempts", () => {
  let time=0;
  const queue=directRetries(()=>time);
  queue.track("a","first");
  queue.track("b","second");
  time=4999;
  assert.equal(queue.next(),undefined);
  time=5000;
  assert.equal(queue.next().peer,"a");
  time=6000;
  const entry=queue.next();
  assert.equal(entry.peer,"b");
  assert.ok(queue.claim(entry));
  queue.reconcile("a",{pendingDelivery:()=>false});
  time=20999;
  assert.equal(queue.next(),undefined);
  time++;
  assert.ok(queue.claim(queue.next()));
  time+=45000;
  assert.ok(queue.claim(queue.next()));
  assert.equal(queue.claim(entry),false);
  time=120000;
  const expired=[];
  assert.equal(queue.next(e=>expired.push(e.id)),undefined);
  assert.equal(queue.current(entry),false);
  assert.deepEqual(expired,["second"]);
  assert.equal(queue.size,0);
  for (let i=0;i<200;i++) queue.track("a",String(i));
  assert.equal(queue.size,128);
  time+=120000;
  assert.equal(queue.next(),undefined);
  assert.equal(queue.size,0);
});

test("manual retry is available only for unconfirmed outgoing text outside the queue", () => {
  const sent=[], events=[];
  const lines=[{}, {data:"eA=="}, {expired:true}, {manifest:{size:1}},
    {mine:false}, {delivered:true}].map(fields=>({
      mine:true, delivered:false, i:crypto.randomUUID(), s:100, b:"example", ...fields,
    }));
  const queue=directRetries();
  const chat=conversation("peer",(_,bytes)=>sent.push(bytes),e=>events.push(e),
    {accepted:true,lines},undefined,undefined,undefined,undefined,{retrying:id=>queue.has(id)});
  const visible=()=>{
    chat.refreshLines();
    return JSON.parse(events.at(-1).slice(11)).filter(l=>l.canRetry).map(l=>l.i);
  };
  assert.deepEqual(visible(),[lines[0].i]);
  queue.track("peer",lines[0].i);
  assert.deepEqual(visible(),[]);
  for (const line of lines.slice(1)) assert.ok(!chat.retryText(line.i));
  assert.equal(sent.length,0);
});

test("lost acceptance is recovered without a second consent prompt", () => {
  const peer="a".repeat(64), sender="b".repeat(64);
  const packets=[], replies=[], events=[];
  const make=saved=>conversation(peer,(_,bytes)=>packets.push(bytes),()=>{},saved);
  const recipient=conversation(sender,(_,bytes)=>replies.push(bytes),e=>events.push(e));
  const first=make();
  assert.ok(first.action(peer,"request",""));
  const id=first.lastRequestId();
  let time=0;
  const queue=directRetries(()=>time);
  queue.track(peer,id);
  const restored=make(JSON.parse(first.snapshot()));
  const encode=m=>new TextEncoder().encode(JSON.stringify(m));
  const decode=bytes=>JSON.parse(new TextDecoder().decode(bytes));
  restored.receive(encode({t:1,b:"",cr:crypto.randomUUID()}));
  assert.ok(restored.pendingDelivery(id));
  assert.ok(recipient.receive(packets[0]));
  assert.ok(recipient.action(sender,"accept",""));
  const accepted=()=>replies.map(decode).filter(m=>m.t===1);
  assert.equal(accepted().length,1);
  time=2999;
  assert.equal(queue.next(),undefined);
  time++;
  assert.ok(queue.claim(queue.next()));
  assert.ok(restored.retryDelivery(id));
  assert.deepEqual(packets[0],packets[1]);
  recipient.receive(packets[1]);
  assert.equal(events.filter(e=>e==="chat:invite").length,1);
  const [lost,repeated]=accepted();
  assert.equal(lost.cr,repeated.cr);
  assert.notEqual(lost.fid,repeated.fid);
  assert.ok(restored.receive(encode(repeated)));
  queue.reconcile(peer,restored);
  assert.equal(queue.size,0);
  assert.equal(restored.retryDelivery(id),false);
  assert.equal(JSON.parse(restored.snapshot()).requestFrame,undefined);
});

test("a changed device list cancels queued and claimed sends only for that contact", () => {
  let now = 0;
  const queue = directRetries(()=>now);
  queue.track("changed","text");
  queue.track("changed","request:invite");
  queue.track("other","still-pending");
  now = 5000;
  const claimed = queue.next();
  assert.equal(claimed.peer,"changed");
  assert.ok(queue.claim(claimed));
  queue.cancelPeer("changed");
  assert.equal(queue.current(claimed),false);
  assert.equal(queue.has("text"),false);
  assert.equal(queue.has("request:invite"),false);
  assert.equal(queue.next().peer,"other");
  assert.equal(queue.size,1);
});
