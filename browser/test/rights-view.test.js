// A member's rights change what they may see. Runs the shipped wasm and chains
// control rows correctly (prevHash = sha256(canonicalBytes||sig)).
//
// This is a runnable check, not a note: it asserts, so a regression fails here
// rather than being discovered by a reader.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createHash, generateKeyPairSync, sign } from "node:crypto";
import { compile } from "../build/web/protocol/space.mjs";
import { signedChannels } from "../src/spaces.js";

const app = await compile(readFileSync("build/web/protocol/space.wasm"));
(await app.instantiate({})).invokeMain();
const { privateKey, publicKey } = generateKeyPairSync("ed25519");
const key = publicKey.export({ format: "der", type: "spki" }).subarray(-32);
const gpk = key.toString("base64");
const owner = "1".repeat(64), gid = "2".repeat(64), other = "3".repeat(64);

// Key order must match ControlEntry.canonicalBytes (group.dart:1117-1161).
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
  return {
    exists: signedChannels(m, rows, bound),
    owner: signedChannels(m, rows, bound, owner),
    other: signedChannels(m, rows, bound, other),
  };
}
const count = (x) => (Array.isArray(x) ? x.length : undefined);

// Before joining, the outsider sees nothing while the owner sees the channel.
let s = push("createChannel", { channel });
assert.equal(count(s.exists), 1, "the channel exists");
assert.equal(count(s.owner), 1, "the owner sees it");
assert.equal(count(s.other), undefined, "a non-member sees nothing");

// Joining grants view, so the same channel becomes visible to them.
s = push("addMember", { target: other, role: "admin" });
assert.equal(count(s.other), 1, "a member sees it");

// Demotion to an ordinary member keeps view: view is not an admin permission.
s = push("setRole", { target: other, role: "member" });
assert.equal(count(s.other), 1, "an ordinary member still sees it");

// Removal takes it away. This is the case that was silently broken: an optional
// Dart parameter did not survive toJS, so the viewer argument was dropped and a
// removed member kept seeing the channel.
s = push("removeMember", { target: other });
assert.equal(count(s.other), undefined, "a removed member sees nothing");
assert.equal(count(s.owner), 1, "the owner is unaffected");
assert.equal(count(s.exists), 1, "the viewer-independent form is unchanged");

// A malformed id is refused, not treated as "no viewer".
assert.equal(signedChannels(m, rows, bound, "nope"), undefined);
assert.equal(signedChannels(m, rows, bound, ""), undefined);

console.log("rights probe: a member's rights change what they see; removal takes it away");
