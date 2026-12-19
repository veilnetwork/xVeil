import test from "node:test";
import assert from "node:assert/strict";
import { publicationSession } from "../src/publication.js";

function peer() {
  const events = [];
  return {events, publish:()=>events.push("publish"), notify:s=>events.push(s)};
}

test("rotation never grants consent, including after a new login", () => {
  const a = peer(), b = peer();
  const first = publicationSession();
  first.connect(a);
  first.rotate();
  assert.deepEqual(a.events, []);
  first.request();
  first.finish(a,true);
  first.rotate();
  assert.deepEqual(a.events, ["publish","published","publish"]);
  const second = publicationSession();
  second.rotate();
  second.connect(b);
  second.rotate();
  assert.deepEqual(b.events, []);
});

test("reconnect replaces pending readback and ignores stale completions", () => {
  const p = publicationSession(), a = peer(), b = peer();
  p.connect(a);
  p.request();
  p.disconnect(a);
  p.rotate();
  p.connect(b);
  p.request();
  assert.equal(p.finish(a,true),false);
  assert.equal(p.finish(b,true),true);
  assert.deepEqual(a.events,["publish"]);
  assert.deepEqual(b.events,["publish","published"]);
});

test("rotation during readback queues one fresh publication even on timeout", () => {
  for (const result of [true,false]) {
    const p = publicationSession(), a = peer();
    p.connect(a);
    p.request();
    p.rotate();
    p.rotate();
    assert.equal(p.finish(a,result),false);
    assert.deepEqual(a.events,["publish","publish"]);
    p.finish(a,false);
    assert.deepEqual(a.events,["publish","publish","unconfirmed"]);
    p.request();
    assert.equal(p.finish(a,true),true);
  }
});
