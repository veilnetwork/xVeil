import assert from "node:assert/strict";
import test from "node:test";
import { conversation } from "../src/chat.js";
import { textRetries } from "../src/text-retry.js";

test("retry keeps the original text ID, body and timestamp, even after losing its receipt", () => {
  const packets = [], replies = [];
  const make = saved => conversation("recipient", (_, bytes)=>packets.push(bytes), ()=>{}, saved);
  const sender = make({accepted:true});
  const receiver = conversation("sender", (_, bytes)=>replies.push(bytes), ()=>{}, {accepted:true});
  assert.ok(sender.action("recipient","message","hello"));
  const id = sender.lastTextId();
  const queue = textRetries(()=>0);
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
  const queue=textRetries(()=>time);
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
  queue.reconcile("a",{pendingText:()=>false});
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
  const queue=textRetries();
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
