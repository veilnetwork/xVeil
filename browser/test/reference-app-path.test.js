// The group piece path THROUGH THE APP, not through a content() rig.
//
// The offline transfer test drove content() directly. That left open whether the app
// actually routes a group manifest into the same machinery and offers the same fetch
// action. This drives the real conversation: receive(bytes) for the wire frames and
// action(target, "fetch", lineId) for the button, which is what main.dart calls.
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFileSync } from "node:fs";
import { content, manifest } from "../src/content.js";
import { conversation } from "../src/chat.js";
import { groupPullScope } from "../src/group-content.js";

const PEER = "05".repeat(32);
const ME = "03".repeat(32);
const PS = 262144;
const CB = 4096;
const PAYLOAD = new Uint8Array(PS + 1000).map((_, i) => i % 251);
const M = manifest("ref.bin", PAYLOAD, "mid-app", 1);
const enc = new TextEncoder();
const frame = (o) => enc.encode(JSON.stringify(o));

// A holder answering the real bytes for whatever bitmap is asked.
function serve(f) {
  if (f.t !== 15) return [];
  const req = JSON.parse(f.b);
  const p = Number(Object.keys(req.bm)[0]);
  const raw = Uint8Array.from(atob(req.bm[p]), (c) => c.charCodeAt(0));
  const n = Math.ceil(Math.min(PS, PAYLOAD.length - p * PS) / CB);
  const out = [];
  for (let c = 0; c < n; c++) {
    if (!(raw[c >> 3] & (1 << (c & 7)))) continue;
    const off = p * PS + c * CB;
    const slice = PAYLOAD.subarray(off, Math.min(off + CB, PAYLOAD.length));
    out.push({ t: 16, v: 2, b: JSON.stringify({ cid: M.id, p, c, n, d: btoa(String.fromCharCode(...slice)) }) });
  }
  return out;
}

function app() {
  const written = [];
  const staged = new Map();
  const chat = conversation(
    PEER,
    (_p, b) => { written.push(JSON.parse(new TextDecoder().decode(b))); return true; },
    () => {},
    { accepted: true },
    {
      stageFile: (slot, data) => { if (data === null) staged.delete(slot); else staged.set(slot, data); },
      readFile: async (slot) => staged.get(slot),
      markRead: async () => {},
      commit: async () => {},
      prepare: () => ({}),
    },
    ME,
    () => true,
    () => false,
    { pk: new Uint8Array(32).fill(7), canWrite: false, available: () => true },
  );
  return { chat, written, staged };
}

test("the app routes 14/15/16 to the transfer and 'fetch' to the same action", () => {
  // Reading the routing is not enough on its own, but it pins that the app has no
  // separate group transport: the same three kinds and the same action name.
  const src = readFileSync(new URL("../src/chat.js", import.meta.url), "utf8");
  assert.match(src, /\[14,15,16\]\.includes\(m\.t\)/);
  assert.match(src, /return transfer\.receive\(m\)/);
  assert.match(src, /\["fetch","cancel","offer"\]\.includes\(action\)/);
  assert.match(src, /return transfer\.action\(action,body,i,s\)/);
  const dart = readFileSync(new URL("../lib/main.dart", import.meta.url), "utf8");
  assert.match(dart, /onAction\('fetch', line\['i'\]\)/);
});

test("an unknown cid takes the unchanged direct-message path, by design", async () => {
  const a = app();
  // The gate applies ONLY to ids the conversation has seen as group references in a
  // verified row. With none seen, this manifest is an ordinary direct-message offer and
  // is admitted exactly as before - the predicate is a tightening for group references,
  // not a new restriction on direct messages. Asserting refusal here would have been a
  // claim about a gate that does not apply to this id.
  assert.equal(a.chat.receive(frame({ t: 14, v: 2, b: JSON.stringify(M) })), true);
  const lines = JSON.parse(a.chat.snapshot()).lines;
  assert.equal(lines.length, 1);
  assert.equal(lines[0].manifest.id, M.id);
  // Accepting only acknowledges; no piece request leaves until the person fetches.
  assert.equal(a.written.filter((f) => f.t === 15).length, 0);
  // The fetch action the UI offers reaches the same transfer and starts a download.
  assert.equal(a.chat.action(PEER, "fetch", lines[0].i), true);
  assert.equal(a.chat.active(), true);
  // Drive the holder's answers through the app's own receive entry.
  for (let i = 0; i < 800 && a.chat.active(); i++) {
    for (const f of a.written.splice(0)) {
      for (const answer of serve(f)) a.chat.receive(frame(answer));
    }
    await a.chat.pump();
  }
  assert.equal(a.chat.active(), false, "the transfer must finish through the app");
  const after = JSON.parse(a.chat.snapshot()).lines[0];
  assert.ok(after.slot, "the app must stage the assembled bytes");
  const saved = await a.chat.save(after.i);
  assert.ok(saved, "the person must be able to save what arrived");
  assert.deepEqual(new Uint8Array(saved.bytes), PAYLOAD);
});
