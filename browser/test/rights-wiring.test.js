// The production call shape must be the viewer-aware one. The previous commit
// added a viewer-aware FUNCTION but left both callers in chat.js passing three
// arguments, so the displayed list was still unchanged by a removal. This pins
// the wiring itself, not just the function.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createHash, generateKeyPairSync, sign } from "node:crypto";
import { compile } from "../build/web/protocol/space.mjs";
import { conversation } from "../src/chat.js";
import { groupFrames, signedChannels } from "../src/spaces.js";

const app = await compile(readFileSync("build/web/protocol/space.wasm"));
(await app.instantiate({})).invokeMain();
const { privateKey, publicKey } = generateKeyPairSync("ed25519");
const key = publicKey.export({ format: "der", type: "spki" }).subarray(-32);
const gpk = key.toString("base64");
const owner = "1".repeat(64), gid = "2".repeat(64), other = "3".repeat(64);

function canonical(r) {
  const m = { v: r.v, gid: r.gid, author: r.author, seq: r.seq, prev: r.prev, op: r.op };
  if (r.target !== undefined) m.target = r.target;
  if (r.role !== undefined) m.role = r.role;
  if (r.channel !== undefined) m.channel = r.channel;
  m.pv = r.pv;
  m.ts = r.ts;
  return Buffer.from(JSON.stringify(m), "utf8");
}
function seal(r) {
  const body = canonical(r);
  const sig = sign(null, body, privateKey);
  return {
    row: { ...r, sig: sig.toString("base64"), apk: gpk },
    hash: createHash("sha256").update(Buffer.concat([body, sig])).digest("hex"),
  };
}
const m = { v: 3, kind: "xveil.space", gid, owner, gpk, name: "Community", ts: 1, alg: "ed25519", desc: "", visibility: "private", discoverable: false };
m.msig = sign(null, Buffer.from(JSON.stringify(m)), privateKey).toString("base64");
const cid = createHash("sha256").update("xveil.space.default-channel.v1:" + gid).digest("hex");
const channel = { v: 1, sid: gid, cid, kind: "text", name: "general", desc: "", position: 0, default: true, archived: false, history: "fromJoin", creator: owner, createdAt: 1 };
const bound = (id, k) => owner === id && key.equals(k);
const rows = [];
let prev = "", seq = 0;
function push(op, extra) {
  const { row, hash } = seal({ v: 2, gid, author: owner, seq, prev, op, pv: 0, ts: seq + 1, ...extra });
  rows.push(row);
  prev = hash;
  seq++;
}
push("createChannel", { channel });
push("addMember", { target: other, role: "member" });

// The source itself must pass the viewer at both call sites. Reading the file is
// the only way to pin the WIRING: a test that calls the function directly would
// pass even with the callers left unwired, which is exactly what happened.
const chat = readFileSync(new URL("../src/chat.js", import.meta.url), "utf8");
const calls = [...chat.matchAll(/(?:signedChannels|channelAccess)\([^)]*\)/g)].map((x) => x[0]);
assert.ok(calls.length >= 2, "chat.js has the two call sites");
for (const call of calls) {
  assert.match(
    call,
    /(?:signedChannels|channelAccess)\([^,]+,[^,]+,authorized,recipient,signer,/,
    `every production call must pass the viewer: ${call}`,
  );
}

// And the shape those callers now use must actually change on removal.
const asCaller = () => signedChannels(m, rows, bound, other);
assert.equal(asCaller()?.length, 1, "a member sees the channel");
push("removeMember", { target: other });
assert.equal(asCaller(), undefined, "a removed member sees nothing through the caller shape");
// The owner is unaffected, and the viewer-independent form still answers existence.
assert.equal(signedChannels(m, rows, bound, owner)?.length, 1);
assert.equal(signedChannels(m, rows, bound)?.length, 1);

console.log("rights wiring: both chat.js call sites pass the viewer; removal takes the channel away");

const events=[];
const dialog=saved=>conversation(owner,()=>true,e=>events.push(e),saved,{},other,bound);
const deliver=async (chat,c)=>{
  for (const frame of groupFrames({m,c,g:[]},other))
    await chat.receive(new TextEncoder().encode(JSON.stringify(frame)));
};
const chatSession=dialog({accepted:true});
await deliver(chatSession,rows.slice(0,-1));
assert.equal(JSON.parse(events.at(-1).slice(12))[0].channels.length,1);
const before=chatSession.snapshot();
await deliver(chatSession,[...rows.slice(0,-1),{...rows.at(-1),sig:rows[0].sig}]);
assert.equal(chatSession.snapshot(),before);
await deliver(chatSession,rows);
assert.equal(events.at(-1),"chat:spaces:[]");
const restored=dialog(JSON.parse(chatSession.snapshot()));
await restored.present();
await deliver(restored,rows.slice(0,-1));
assert.equal(events.at(-1),"chat:spaces:[]");
assert.equal(JSON.parse(restored.snapshot()).roots[0].c.length,rows.length);
