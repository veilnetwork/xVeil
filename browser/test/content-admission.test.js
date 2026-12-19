// The optional admission predicate on an unsolicited manifest. Omitting it must
// preserve the old behaviour exactly; supplying it must refuse a manifest the caller
// did not open a scope for. This is the receive half of the group pull admission whose
// send half is src/group-content.js.
import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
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

test("chat.js supplies the predicate and gates only group references", () => {
  // Pin the WIRING, not just the predicate: a test of content() alone would pass with
  // the caller left unwired, which is how an earlier increment went wrong.
  const chat = readFileSync(new URL("../src/chat.js", import.meta.url), "utf8");
  assert.match(
    chat,
    /content\(lines,history,write,append,show,notify,m=>!groupRefs\.has\(m\.id\),/,
    "the conversation must pass its admission predicate",
  );
  // A direct-message offer is not a known group reference, so it keeps the old path.
  assert.match(
    chat,
    /allowed:cid=>refWhere\.get\(cid\)\?\.has\(requestedGroups\.get\(cid\)\) && pullScope\.allowed\(peer,cid,performance\.now\(\)\)/,
    "only ids seen as group references may be gated",
  );
  // And the set is filled from verified rows, not from the wire frame.
  assert.match(chat, /a\?\.reference && typeof a\.cid==="string"/);
});
