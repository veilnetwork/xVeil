// Does the channel-list path reflect a rights change? The claim under test was
// that it does. This extends the policy.js harness with addMember -> setRole
// (demotion) -> removeMember and prints the list each time.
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
const signature = (obj) => sign(null, Buffer.from(JSON.stringify(obj)), privateKey).toString("base64");
const m = { v: 3, kind: "xveil.space", gid, owner, gpk, name: "Community", ts: 1, alg: "ed25519", desc: "", visibility: "private", discoverable: false };
m.msig = signature(m);
const cid = createHash("sha256").update("xveil.space.default-channel.v1:" + gid).digest("hex");
const channel = { v: 1, sid: gid, cid, kind: "text", name: "general", desc: "", position: 0, default: true, archived: false, history: "fromJoin", creator: owner, createdAt: 1 };
const signed = (e) => ({ ...e, sig: signature(e), apk: gpk });
const bound = (id, k) => owner === id && key.equals(k);

const rows = [{ v: 2, gid, author: owner, seq: 0, prev: "", op: "createChannel", channel, pv: 0, ts: 1 }];
const show = (label) => {
  const out = signedChannels(m, rows.map(signed), bound);
  console.log(label, JSON.stringify(out));
};
show("createChannel only        =>");
rows.push({ v: 2, gid, author: owner, seq: 1, prev: "", op: "addMember", target: other, role: "admin", pv: 0, ts: 2 });
show("+addMember(admin)         =>");
rows.push({ v: 2, gid, author: owner, seq: 2, prev: "", op: "setRole", target: other, role: "member", pv: 0, ts: 3 });
show("+setRole(member) demotion =>");
rows.push({ v: 2, gid, author: owner, seq: 3, prev: "", op: "removeMember", target: other, pv: 0, ts: 4 });
show("+removeMember             =>");
