// The GROUP path through the app, with the gate actually deciding.
//
// An earlier case claimed this and did not do it: with no verified reference row the
// conversation's groupRefs was empty, so `admit` short-circuited true and
// pullScope.allowed was never consulted. What ran was the direct-message path.
//
// This seeds a VERIFIED channel row carrying attachment.reference by ingesting a bundle
// minted with the shipped Dart constructors, then calls fetchReference to open the scope,
// and only then feeds the manifest - so the group gate is what decides admission.
import assert from "node:assert/strict";
import { test } from "node:test";
import { execFileSync } from "node:child_process";
import { readFile } from "node:fs/promises";
import { ed25519 } from "@noble/curves/ed25519.js";
import init, { content_request } from "../web/protocol/veil.js";
import { manifest } from "../src/content.js";
import { compile } from "../build/web/protocol/space.mjs";
import { conversation } from "../src/chat.js";

await init({
  module_or_path: await readFile(new URL("../web/protocol/veil_bg.wasm", import.meta.url)),
});

const SK = new Uint8Array(32).fill(7);
const PK = ed25519.getPublicKey(SK);
const ME = "0871f3aabc26e4582c508af5c03884e6a96f0989d1dd8cfb49cd17ed25792433";
const PS = 262144;
const CB = 4096;
const PAYLOAD = new Uint8Array(PS + 1000).map((_, i) => i % 251);
const root = new URL("..", import.meta.url).pathname;
// The channel reader lives in the space wasm module; the app installs it on globalThis.
const spaceApp = await compile(await readFile(new URL("../build/web/protocol/space.wasm", import.meta.url)));
(await spaceApp.instantiate({})).invokeMain();
const enc = new TextEncoder();
const frame = (o) => enc.encode(JSON.stringify(o));

function mintBundle(cid) {
  const out = execFileSync("dart", ["run", "tool/mint_read_bundle.dart", "none", ME, cid], {
    cwd: root, encoding: "utf8", env: { ...process.env, TMPDIR: "/private/tmp" },
  });
  return JSON.parse(out.split("\n").find((l) => l.startsWith("{")));
}


test("a verified reference row makes the group gate decide, and the ask opens the scope", async () => {
  // The manifest id must BE the reference cid the row names, so the gate applies to it.
  const M = manifest("ref.bin", PAYLOAD, "mid-group", 1);
  const b = mintBundle(M.id);
  // present() restores roots from the saved state through remember(), which is the
  // app's own ingestion path. applyDelta only EXTENDS a space already held.
  const written = [];
  const notices = [];
  const staged = new Map();
  const entry = { m: b.m, c: b.c, g: b.g, ke: [b.ke], own: [] };
  const chat = conversation(
    "01".repeat(32),
    (_p, x) => { written.push(JSON.parse(new TextDecoder().decode(x))); return true; },
    (n) => { if (typeof n === "string") notices.push(n); },
    { accepted: true, roots: [entry] },
    {
      stageFile: (s, d) => { if (d === null) staged.delete(s); else staged.set(s, d); },
      readFile: async (s) => staged.get(s),
      markRead: async () => {}, commit: async () => {}, prepare: () => ({}),
    },
    ME,
    () => true,
    () => new Uint8Array(Buffer.from(b.open, "base64")),
    {
      pk: PK,
      canWrite: false,
      available: () => true,
      signRequest: (bytes) => ed25519.sign(bytes, SK),
      requestBytes: (...a) => content_request(...a),
      route: async () => true,
      member: () => true,
    },
  );
  const a = { chat, written, staged };
  await a.chat.present();
  assert.equal(a.chat.ownsSpace(b.m.gid), true, "the verified space must be held");

  // Before asking, the gate must refuse this cid: it is a known group reference and no
  // scope is open. This is the assertion the earlier case never reached.
  assert.equal(a.chat.receive(frame({ t: 14, v: 2, b: JSON.stringify(M) })), false);
  assert.equal(JSON.parse(a.chat.snapshot()).lines.length, 0);

  // The group ask opens the scope and a kind-26 request leaves.
  assert.equal(await a.chat.fetchReference(M.id), true, "the group ask must be sent");
  const ask = a.written.find((f) => f.t === 26);
  assert.ok(ask, "a groupContentRequest must leave");
  const body = JSON.parse(ask.b);
  assert.equal(body.cid, M.id);
  assert.equal(body.req, ME);

  // Now the same manifest is admitted, because the scope is open.
  assert.equal(a.chat.receive(frame({ t: 14, v: 2, b: JSON.stringify(M) })), true);
  const lines = JSON.parse(a.chat.snapshot()).lines;
  assert.equal(lines.length, 1);
  assert.equal(lines[0].manifest.id, M.id);

  // And the GROUP case must finish, not merely be admitted. Drive the holder's answers
  // back through the app's own receive and pump until the transfer settles, then read
  // the bytes the way the person would. Without this the group leg would stop at
  // admission while only the direct-message case had ever assembled anything.
  assert.equal(a.chat.action("01".repeat(32), "fetch", lines[0].i), true);
  assert.equal(a.chat.active(), true);
  const serve = (f) => {
    if (f.t !== 15) return [];
    const req = JSON.parse(f.b);
    const p = Number(Object.keys(req.bm)[0]);
    const raw = Uint8Array.from(atob(req.bm[p]), (ch) => ch.charCodeAt(0));
    const n = Math.ceil(Math.min(PS, PAYLOAD.length - p * PS) / CB);
    const out = [];
    for (let c = 0; c < n; c++) {
      if (!(raw[c >> 3] & (1 << (c & 7)))) continue;
      const off = p * PS + c * CB;
      const slice = PAYLOAD.subarray(off, Math.min(off + CB, PAYLOAD.length));
      out.push({
        t: 16,
        v: 2,
        b: JSON.stringify({ cid: M.id, p, c, n, d: btoa(String.fromCharCode(...slice)) }),
      });
    }
    return out;
  };
  for (let i = 0; i < 800 && a.chat.active(); i++) {
    for (const f of a.written.splice(0)) {
      for (const answer of serve(f)) a.chat.receive(frame(answer));
    }
    await a.chat.pump();
  }
  assert.equal(a.chat.active(), false, "the group transfer must finish through the app");
  const after = JSON.parse(a.chat.snapshot()).lines[0];
  assert.ok(after.slot, "the app must stage the assembled group bytes");
  const saved = await a.chat.save(after.i);
  assert.ok(saved, "the person must be able to save what arrived");
  assert.deepEqual(new Uint8Array(saved.bytes), PAYLOAD);

  // The claim "the same fetch action the interface offers" must be about what the UI is
  // actually GIVEN, not about a button existing somewhere. show() publishes the line map
  // the Dart widget reads: size present, mine false, available false and percent absent
  // before the download is exactly the branch that renders onAction('fetch', line['i']).
  const shown = notices
    .filter((n) => n.startsWith("chat:lines:"))
    .map((n) => JSON.parse(n.slice(11))[0]);
  const before = shown.find((l) => l.size === M.size && l.available === false && l.percent == null);
  assert.ok(before, "the UI must be given a fetchable line before the download");
  assert.equal(before.mine, false);
  const done = shown.at(-1);
  assert.equal(done.available, true, "after assembly the UI is given the save branch instead");
});
