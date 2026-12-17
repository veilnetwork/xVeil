// The browser's content_request against the SHIPPED Dart codec, byte for byte.
//
// content_request builds the signed bytes from a reading of
// GroupContentRequest.canonicalBytes. Reading is not checking: this compares its output
// with what the real producer emits, the same way the admission verifier was checked
// against the native certificate encoder.
//
// Regenerate the fixture with:
//   dart run browser/tool/mint_content_request.dart > test/fixtures/content-request.jsonl
// The requester in it is BLAKE3 of the ed25519 PUBLIC key for seed [7u8;32], from
// cargo run --example node_id_hex. Hashing the seed instead matched only while the key
// was treated as opaque bytes; with the real public key it does not, and the refusal is
// the correct one.
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFile } from "node:fs/promises";
import { ed25519 } from "@noble/curves/ed25519.js";
import init, { content_request } from "../web/protocol/veil.js";

await init({
  module_or_path: await readFile(new URL("../web/protocol/veil_bg.wasm", import.meta.url)),
});

const raw = await readFile(new URL("./fixtures/content-request.jsonl", import.meta.url), "utf8");
const cases = raw.trim().split("\n").map((l) => JSON.parse(l));
assert.equal(cases.length, 2);

const PK = ed25519.getPublicKey(new Uint8Array(32).fill(7));

test("the signed bytes match the shipped codec exactly, scoped and plain", () => {
  for (const c of cases) {
    const mine = content_request(
      c.gid,
      c.cid,
      c.requester,
      c.nonce,
      BigInt(c.ts),
      c.channelId ?? undefined,
      c.channelEpoch == null ? undefined : BigInt(c.channelEpoch),
      PK,
    );
    const theirs = Buffer.from(c.canonical, "base64").toString("utf8");
    assert.equal(mine, theirs, c.name);
  }
});

test("an incomplete channel scope is refused before anything is sent", () => {
  const c = cases.find((x) => x.name === "scoped");
  assert.throws(() =>
    content_request(c.gid, c.cid, c.requester, c.nonce, BigInt(c.ts), c.channelId, undefined, PK),
  );
  assert.throws(() =>
    content_request(c.gid, c.cid, c.requester, c.nonce, BigInt(c.ts), undefined, 2n, PK),
  );
  assert.throws(() =>
    content_request(c.gid, c.cid, c.requester, c.nonce, BigInt(c.ts), c.channelId, 0n, PK),
  );
});

test("a requester that is not BLAKE3 of the key is refused", () => {
  const c = cases[0];
  assert.throws(() =>
    content_request(c.gid, c.cid, "09".repeat(32), c.nonce, BigInt(c.ts), undefined, undefined, PK),
  );
});
