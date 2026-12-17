// fetchReference must open the pull scope and send a signed request, taking the group,
// channel and epoch from a VERIFIED row. The canonical bytes come from the real wasm
// module, so the body is the producer's rather than a hand-made one.
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFileSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { ed25519 } from "@noble/curves/ed25519.js";
import init, { content_request } from "../web/protocol/veil.js";
import { conversation } from "../src/chat.js";

await init({
  module_or_path: await readFile(new URL("../web/protocol/veil_bg.wasm", import.meta.url)),
});

const SK = new Uint8Array(32).fill(7);
const PK = ed25519.getPublicKey(SK);
const PEER = "05".repeat(32);
const ME = "03".repeat(32);
const CID = "0a".repeat(32);

function side(signOk = true) {
  const frames = [];
  const chat = conversation(
    PEER,
    (_p, b) => { frames.push(JSON.parse(new TextDecoder().decode(b))); return true; },
    () => {},
    { accepted: true },
    { readFile: () => undefined, markRead: async () => {}, commit: async () => {}, prepare: () => ({}) },
    ME,
    () => true,
    () => false,
    {
      pk: PK,
      canWrite: false,
      available: () => true,
      signRequest: (bytes) => (signOk ? ed25519.sign(bytes, SK) : undefined),
      requestBytes: (...a) => content_request(...a),
    },
  );
  return { chat, frames };
}

test("without a verified reference row nothing is asked", async () => {
  const { chat, frames } = side();
  assert.equal(await chat.fetchReference(CID), false);
  assert.equal(frames.length, 0, "no frame may leave for an unknown reference");
});

test("a refused signature sends nothing", async () => {
  const { chat, frames } = side(false);
  assert.equal(await chat.fetchReference(CID), false);
  assert.equal(frames.length, 0);
});

test("the ask signs the same timestamp it sends", async () => {
  // The signed bytes and the body must carry ONE ts. Reading Date.now() twice would
  // sign a different ts than the holder receives, and its verify is over the body.
  const src = readFileSync(new URL("../src/chat.js", import.meta.url), "utf8");
  const body = src.slice(src.indexOf("async fetchReference(cid)"), src.indexOf("async present()"));
  assert.ok(body.length > 0, "fetchReference is present");
  // Count clock readings in CODE, not in the comment that explains the rule.
  const code = body.replace(/\/\/[^\n]*/g, "");
  assert.equal(
    (code.match(/Date\.now\(\)/g) ?? []).length,
    1,
    "exactly one clock reading may feed the ask",
  );
  assert.match(body, /const ts=Date\.now\(\)/);
  assert.match(body, /BigInt\(ts\)/);
  assert.match(body, /tsMs:BigInt\(ts\)/);
  assert.match(body, /now:ts/);
});

test("the wiring takes its scope from the verified row and opens it before sending", () => {
  // Pin the WIRING: a unit test of requestGroupContent alone would pass with the
  // conversation left unwired, which is how earlier increments went wrong.
  const src = readFileSync(new URL("../src/chat.js", import.meta.url), "utf8");
  assert.match(src, /refWhere\.set\(a\.cid,\{gid:m\.gid,channel:row\.channel,epoch:row\.epoch\}\)/);
  assert.match(src, /canonical:\(\)=>canonical/, "the produced bytes are passed through, not reassembled");
  assert.match(src, /holder:peer/);
  assert.match(src, /scope:pullScope/);
  const browser = readFileSync(new URL("../src/browser.js", import.meta.url), "utf8");
  assert.match(browser, /signRequest:data=>probe\.sign_content_request\(data,now\(\)\)/);
  assert.match(browser, /requestBytes:async\(\.\.\.a\)=>\(await protocol\)\.content_request\(\.\.\.a\)/);
  // The reader must publish the row's epoch, or a scoped request cannot name it.
  const policy = readFileSync(new URL("../tool/space_policy.dart", import.meta.url), "utf8");
  assert.match(policy, /'epoch': msg\.membershipEpoch/);
});
