// The piece transfer for a group reference, end to end and OFFLINE: a manifest admitted
// only inside an opened scope, piece requests, hash-checked assembly, and the stored
// bytes. No live peer is needed because the transport is the same 1:1 piece machinery.
//
// This is the leg the plan named as not driven. It exercises content()'s real receive and
// pump, with a holder side that answers from the real bytes.
import assert from "node:assert/strict";
import { test } from "node:test";
import { content, manifest } from "../src/content.js";
import { groupPullScope } from "../src/group-content.js";

const HOLDER = "05".repeat(32);
const PS = 262144;
const CB = 4096;

// Two pieces' worth plus a remainder, so assembly crosses a piece boundary.
const PAYLOAD = new Uint8Array(PS + 1000).map((_, i) => i % 251);
const M = manifest("ref.bin", PAYLOAD, "mid-ref", 1);

// A holder that serves the real bytes for whatever bitmap is asked.
// The request body is {cid, bm:{p:base64mask}} and a piece answer must carry cid, p, c,
// n and d - the receiver matches on cid, not mid.
function holder() {
  return (frame) => {
    if (frame.t !== 15) return [];
    const req = JSON.parse(frame.b);
    const p = Number(Object.keys(req.bm)[0]);
    const raw = Uint8Array.from(atob(req.bm[p]), (c) => c.charCodeAt(0));
    const n = Math.ceil(Math.min(PS, PAYLOAD.length - p * PS) / CB);
    const out = [];
    for (let c = 0; c < n; c++) {
      if (!(raw[c >> 3] & (1 << (c & 7)))) continue;
      const off = p * PS + c * CB;
      const slice = PAYLOAD.subarray(off, Math.min(off + CB, PAYLOAD.length));
      out.push({
        t: 16,
        v: 2,
        b: JSON.stringify({
          cid: M.id,
          p,
          c,
          n,
          d: btoa(String.fromCharCode(...slice)),
        }),
      });
    }
    return out;
  };
}

function rig(scopeOpen) {
  const scope = groupPullScope();
  if (scopeOpen) scope.open(HOLDER, M.id, 0);
  const lines = [];
  const written = [];
  // store() hands the assembled bytes to history.stageFile under a random slot, not to
  // a `file` field on the line. Capture them there.
  const staged = new Map();
  const history = {
    stageFile: (slot, data) => {
      if (data === null) staged.delete(slot);
      else staged.set(slot, data);
    },
    readFile: () => undefined,
    markRead: async () => {},
    commit: async () => {},
    prepare: () => ({}),
  };
  const serve = holder();
  const transfer = content(
    lines,
    history,
    (f) => { written.push(f); return true; },
    (l) => { lines.push(l); },
    () => {},
    () => {},
    (m) => scope.allowed(HOLDER, m.id, 0),
  );
  // Feed the holder's answers back in, and drive the retry pump until it settles.
  const step = () => {
    for (const f of written.splice(0)) {
      for (const answer of serve(f)) transfer.receive(answer);
    }
  };
  return { transfer, lines, written, staged, step, scope };
}

test("a manifest outside an opened scope is refused and nothing is requested", () => {
  const r = rig(false);
  assert.equal(r.transfer.receive({ t: 14, v: 2, b: JSON.stringify(M) }), false);
  assert.equal(r.lines.length, 0);
  assert.equal(r.written.length, 0, "no piece request may leave for an unasked manifest");
});
test("a corrupted piece is refused at once, and only a retry with good bytes completes", async () => {
  const r = rig(true);
  r.transfer.receive({ t: 14, v: 2, b: JSON.stringify(M) });
  r.transfer.action("fetch", M.mid);
  // Intercept the first window before any part reaches the receiver.
  const first = r.written.splice(0).find((f) => f.t === 15);
  assert.ok(first, "a piece request must have been written");
  const answers = holder()(first);
  assert.ok(answers.length > 0);
  const bad = JSON.parse(answers[0].b);
  const raw = Uint8Array.from(atob(bad.d), (ch) => ch.charCodeAt(0));
  raw[0] ^= 0xff;
  bad.d = btoa(String.fromCharCode(...raw));
  r.transfer.receive({ t: 16, v: 2, b: JSON.stringify(bad) });
  for (const answer of answers.slice(1)) r.transfer.receive(answer);
  // Finish all windows of this piece, without pumping the retry yet.
  while (r.written.length) r.step();
  assert.equal(r.transfer.active(), true);
  // The piece hash must reject it immediately: nothing staged yet. A later retry with
  // the holder's real bytes may then complete - that is recovery, not acceptance of the
  // corrupted ones, and the final assembly is byte-exact below.
  assert.equal(r.lines[0].slot, undefined, "corrupted bytes must not be staged");
  assert.equal(r.staged.size, 0);
  for (let i = 0; i < 800 && r.transfer.active(); i++) {
    r.step();
    await r.transfer.pump();
  }
  assert.equal(r.transfer.active(), false);
  assert.deepEqual(new Uint8Array(r.staged.get(r.lines[0].slot)), PAYLOAD);
});

test("inside an opened scope the pieces assemble to the exact bytes", async () => {
  const r = rig(true);
  assert.equal(r.transfer.receive({ t: 14, v: 2, b: JSON.stringify(M) }), true);
  assert.equal(r.lines.length, 1);
  // Accepting the manifest only appends the line and acknowledges it. The download
  // starts on an explicit "fetch" action, exactly as a person pressing the button does.
  // The fetch action takes the line id as its BODY (action(kind, body, ...)), not as
  // the third argument.
  assert.equal(r.transfer.action("fetch", M.mid), true);
  assert.equal(r.transfer.active(), true, "the fetch must start a download");
  // Drive request/answer rounds. Each piece is hash-checked before the next is asked.
  for (let i = 0; i < 800 && r.transfer.active(); i++) {
    r.step();
    await r.transfer.pump();
  }
  assert.equal(r.transfer.active(), false, "the transfer must finish");
  const line = r.lines[0];
  assert.ok(line.slot, "the assembled bytes must be staged under a slot on the line");
  assert.deepEqual(new Uint8Array(r.staged.get(line.slot)), PAYLOAD);
});

test("a missing chunk is retried in a bounded window without re-requesting stored chunks", async t => {
  let now = 0;
  t.mock.method(performance, "now", () => now);
  const r = rig(true);
  r.transfer.receive({ t: 14, v: 2, b: JSON.stringify(M) });
  r.transfer.action("fetch", M.mid);
  const take = () => holder()(r.written.splice(0).find(f => f.t === 15));
  const first = take();
  assert.equal(first.length, 16);
  const lost = first.splice(3, 1)[0];
  for (const f of first) r.transfer.receive(f);
  now = 4000;
  await r.transfer.pump();
  const next = take();
  assert.deepEqual(next.map(f => JSON.parse(f.b).c), [3, ...Array.from({ length: 15 }, (_, i) => 16+i)]);
  r.transfer.receive(lost);
  for (const f of next) r.transfer.receive(f);
  for (let i = 0; i < 8 && r.transfer.active(); i++) r.step();
  assert.equal(r.transfer.active(), false);
  assert.deepEqual(r.staged.get(r.lines[0].slot), PAYLOAD);
});
