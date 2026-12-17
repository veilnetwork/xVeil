// The optional admission predicate on an unsolicited manifest. Omitting it must
// preserve the old behaviour exactly; supplying it must refuse a manifest the caller
// did not open a scope for. This is the receive half of the group pull admission whose
// send half is src/group-content.js.
import test from "node:test";
import assert from "node:assert/strict";
import { content, manifest } from "../src/content.js";
import { groupPullScope } from "../src/group-content.js";

const HOLDER = "05".repeat(32);
const bytes = Buffer.alloc(4096, 7);
const m = manifest("ref.bin", bytes, "mid-1", 1);

function side(admit) {
  const lines = [], written = [], appended = [];
  const transfer = content(
    lines,
    [],
    (f) => { written.push(f); return true; },
    (l) => { appended.push(l); lines.push(l); },
    () => {},
    () => {},
    admit,
  );
  return { lines, written, appended, transfer };
}

// The manifest frame body is what validate() parses; hand it the manifest itself.
const frame = { t: 14, v: 2, b: JSON.stringify(m) };

test("omitting the predicate preserves the old behaviour", () => {
  const s = side(undefined);
  const ok = s.transfer.receive(frame);
  assert.equal(ok, true);
  assert.equal(s.appended.length, 1);
});

test("a predicate that refuses stops an unsolicited manifest", () => {
  const s = side(() => false);
  const ok = s.transfer.receive(frame);
  assert.equal(ok, false);
  assert.equal(s.appended.length, 0, "nothing may be appended for an unasked answer");
});

test("a group answer is admitted only inside a scope this side opened", () => {
  const scope = groupPullScope();
  const admit = (mm) => scope.allowed(HOLDER, mm.id, 1000);
  const refused = side(admit);
  assert.equal(refused.transfer.receive(frame), false);
  assert.equal(refused.appended.length, 0);
  // Open the scope, as requestGroupContent does before the request leaves.
  scope.open(HOLDER, m.id, 1000);
  const admitted = side(admit);
  assert.equal(admitted.transfer.receive(frame), true);
  assert.equal(admitted.appended.length, 1);
});

test("an expired scope no longer admits the answer", () => {
  const scope = groupPullScope();
  scope.open(HOLDER, m.id, 0);
  const s = side((mm) => scope.allowed(HOLDER, mm.id, 10 * 60 * 1000));
  assert.equal(s.transfer.receive(frame), false);
  assert.equal(s.appended.length, 0);
});
