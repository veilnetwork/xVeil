import test from "node:test";
import assert from "node:assert/strict";
import { linkGate } from "../src/link-gate.js";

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
