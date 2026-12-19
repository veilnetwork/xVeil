import { groupFrames } from "../src/spaces.js";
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

function mintBundle(cid, op) {
  const out = execFileSync("dart", ["--packages=.dart_tool/package_config.json", "tool/mint_read_bundle.dart", op, ME, cid], {
    cwd: root, encoding: "utf8",
  });
  return JSON.parse(out.split("\n").find((l) => l.startsWith("{")));
}


test("a verified reference row makes the group gate decide, and the ask opens the scope", async () => {
  // The manifest id must BE the reference cid the row names, so the gate applies to it.
  const M = manifest("ref.bin", PAYLOAD, "mid-group", 1);
  const b = mintBundle(M.id, "withRemoval");
  const second = mintBundle(M.id, "second");
  const keys = [b,second];
  // present() restores roots from the saved state through remember(), which is the
  // app's own ingestion path. applyDelta only EXTENDS a space already held.
  const written = [];
  const notices = [];
  const staged = new Map();
  const entry = { m: b.m, c: b.c, g: b.g, ke: [b.ke], own: [] };
  const chat = conversation(
    "01".repeat(32),
    (_p, x) => { written.push(JSON.parse(new TextDecoder().decode(x))); return true; },
    (n) => { notices.push(n); },
    { accepted: true, roots: [entry, {m:second.m,c:second.c,g:second.g,ke:[second.ke],own:[]}] },
    {
      stageFile: (s, d) => { if (d === null) staged.delete(s); else staged.set(s, d); },
      readFile: async (s) => staged.get(s),
      markRead: async () => {}, commit: async () => {}, prepare: () => ({}),
    },
    ME,
    () => true,
    () => new Uint8Array(Buffer.from(keys.shift().open, "base64")),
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

  a.chat.receive(frame({ t:40,v:2,b:JSON.stringify(M) }));
  assert.equal(a.chat.active(),false);
  assert.equal(a.written.length,0);
  // The group ask opens the scope and a kind-26 request leaves.
  assert.equal(await a.chat.fetchReference(M.id,"00".repeat(32)),false);
  assert.equal(a.written.length,0);
  assert.equal(await a.chat.fetchReference(M.id,b.m.gid), true, "the group ask must be sent");
  const ask = a.written.find((f) => f.t === 26);
  assert.ok(ask, "a groupContentRequest must leave");
  const body = JSON.parse(ask.b);
  assert.equal(body.cid, M.id);
  assert.equal(body.gid,b.m.gid);
  assert.equal(body.req, ME);

  assert.equal(body.chid,undefined);
  assert.equal(body.cep,undefined);
  a.chat.receive(frame({t:14,v:2,b:JSON.stringify(M)}));
  assert.equal(JSON.parse(a.chat.snapshot()).lines.length,0);
  const offer={...M};
  delete offer.mid;
  assert.equal(a.chat.receive(frame({ t: 40, v: 2, b: JSON.stringify(offer) })),false);
  assert.equal(JSON.parse(a.chat.snapshot()).lines.length,0);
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
      assert.notEqual(f.t,5);
      for (const answer of serve(f)) a.chat.receive(frame(answer));
    }
    await a.chat.pump();
  }
  assert.equal(a.chat.active(), false, "the group transfer must finish through the app");
  assert.ok(!a.written.some(f=>f.t===5),"group downloads do not send direct receipts");
  assert.equal(JSON.parse(a.chat.snapshot()).lines.length,0);
  assert.equal(staged.size,0);
  const files=notices.filter(n=>n?.file);
  assert.equal(files.length,1);
  assert.deepEqual(files[0].file.bytes,PAYLOAD);
  assert.equal(files[0].file.name,M.name);
  a.chat.receive(frame({t:40,v:2,b:JSON.stringify(offer)}));
  assert.equal(a.chat.active(),false);
  // The same bytes remain visible in another group. This cannot extend
  // a pull that was authorized by the revoked group.
  assert.equal(await chat.fetchReference(M.id,b.m.gid),true);
  chat.receive(frame({t:40,v:2,b:JSON.stringify(offer)}));
  assert.equal(chat.active(),true);
  for(const f of groupFrames({m:b.m,c:b.removed,g:[]},ME)) await chat.receive(frame(f));
  await chat.pump();
  assert.equal(chat.active(),false);
  assert.equal(await chat.fetchReference(M.id,b.m.gid),false);
  assert.equal(await chat.fetchReference(M.id,second.m.gid),true);
  assert.equal(notices.filter(n=>n?.file).length,1);
});

test("rotation cancels a protected transfer even when the ordinary channel references the same CID", async () => {
  const m=manifest("sealed.bin",PAYLOAD,"protected",1);
  const b=mintBundle(m.id,"mixed");
  const frames=[],views=[];
  let hold=false,release;
  const chat=conversation(b.m.owner,(_,x)=>{
    frames.push(JSON.parse(new TextDecoder().decode(x)));
    return true;
  },e=>views.push(e),{accepted:true},{},ME,
    (id,pk)=>id===b.m.owner && Buffer.from(b.m.gpk,"base64").equals(pk),
    blob=>new Uint8Array(Buffer.from(blob[0]===9?b.open:b.opened[blob[0]-1],"base64")),{
      pk:PK,signRequest:bytes=>ed25519.sign(bytes,SK),
      requestBytes:async(...a)=>{
        const canonical=content_request(...a);
        if(hold) await new Promise(resolve=>{release=resolve;});
        return canonical;
      },
    });
  const ingest=async delta=>{
    for(const f of groupFrames({m:b.m,g:[],...delta},ME,false,true)) await chat.receive(frame(f));
    return JSON.parse(views.findLast(e=>e.startsWith("chat:spaces:")).slice(12))[0];
  };
  const initial={c:b.c.slice(0,4),g:[...b.g,b.hidden[0]],ke:[b.ke],cke:[b.ownerGrants[0],b.cke[0]]};
  const first=await ingest(initial);
  const ch=first.messages[2].attachment.channelId;
  assert.equal(first.messages[2].attachment.channelEpoch,1);
  const ask=ep=>chat.fetchReference(m.id,b.m.gid,ch,ep);
  assert.equal(await ask(undefined),false);
  assert.equal(await ask(2),false);
  hold=true;
  const delayed=ask(1);
  hold=false;
  assert.equal(await ask(1),true);
  const body=JSON.parse(frames.find(f=>f.t===26).b);
  assert.equal(body.chid,ch);
  assert.equal(body.cep,1);
  assert.equal(await chat.fetchReference(m.id,b.m.gid),false);
  const offer=frame({t:40,v:2,b:JSON.stringify(m)});
  chat.receive(offer);
  assert.equal(chat.active(),true);
  const hidden=await ingest({c:[b.c[4]]});
  assert.equal(hidden.messages.length,2);
  release();
  assert.equal(await delayed,false);
  assert.equal(chat.active(),false);
  chat.receive(offer);
  assert.equal(chat.active(),false);
  const renewed=await ingest({c:b.c,cke:[b.cke[1],b.ownerGrants[1]],g:[...initial.g,b.hidden[1]]});
  assert.equal(renewed.messages[2].attachment.channelEpoch,2);
  assert.equal(await ask(1),false);
  assert.equal(await ask(2),true);
});
