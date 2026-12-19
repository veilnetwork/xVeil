import test from "node:test";
import assert from "node:assert/strict";
import { checkRecipients, linkGate } from "../src/link-gate.js";

test("an earlier document lookup cannot release new linked actions", async () => {
  let requests = 0;
  const sent = [];
  const gate = linkGate(() => requests++, assert.fail);
  gate.check();
  gate.enqueue(() => sent.push(1));
  gate.enqueue(() => sent.push(2));
  await gate.verified();
  assert.equal(requests, 2);
  assert.deepEqual(sent, []);
  await gate.verified();
  assert.deepEqual(sent, [1, 2]);
  gate.enqueue(() => sent.push(3));
  gate.close();
  await gate.verified();
  assert.deepEqual(sent, [1, 2]);
});

test("a failed check cannot grow the linked action queue indefinitely", () => {
  let aborted = false;
  const gate = linkGate(() => {}, () => { aborted = true; gate.close(); });
  for (let i=0; i<20; i++) gate.enqueue(assert.fail);
  assert.equal(aborted,true);
});

test("the next lookup starts after the authorized batch is committed", async () => {
  const events=[];
  const gate=linkGate(()=>events.push("lookup"),assert.fail);
  gate.enqueue(async()=>{ await Promise.resolve(); events.push("commit"); });
  gate.enqueue(()=>events.push("next"));
  await gate.verified();
  assert.deepEqual(events,["lookup","commit","lookup"]);
  await gate.verified();
  assert.deepEqual(events,["lookup","commit","lookup","next"]);
});

test("every multi-device member must refresh after the draft was submitted",async()=>{
  const requests=[];
  const gate=id=>linkGate(()=>requests.push(id),assert.fail);
  const a=gate("a"), b=gate("b");
  b.check();
  let sent=0;
  checkRecipients([a,b],()=>sent++,assert.fail);
  assert.deepEqual(requests,["b","a"]);
  await b.verified();
  await a.verified();
  assert.equal(sent,0);
  assert.deepEqual(requests,["b","a","b"]);
  await b.verified();
  assert.equal(sent,1);
});

test("a withdrawn recipient cancels both queued and pending drafts exactly once",async()=>{
  const a=linkGate(()=>{},assert.fail), b=linkGate(()=>{},assert.fail);
  let failed=0;
  for (let i=0;i<2;i++) checkRecipients([a,b],assert.fail,()=>failed++);
  b.close();
  assert.equal(failed,2);
  await a.verified();
  await a.verified();
  await b.verified();
  a.close();
  assert.equal(failed,2);
});
