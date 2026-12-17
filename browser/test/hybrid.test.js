// A browser-generated hybrid identity must be one the NETWORK accepts, not merely
// one this module likes. These run the real wasm module in node and check the
// bytes against the native layout constants.
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFile } from "node:fs/promises";
import init, { HybridIdentity, FalconLevel } from "../web/protocol/veil.js";

await init({
  module_or_path: await readFile(new URL("../web/protocol/veil_bg.wasm", import.meta.url)),
});

// From veil-crypto/src/signature.rs: [32 ed_pk][897 falcon_pk] = 929.
const HYBRID_PK = 32 + 897;

test("the browser can generate a hybrid identity at all", () => {
  const id = HybridIdentity.generate(new Uint8Array(48).fill(3));
  const pk = id.public_key();
  assert.equal(pk.length, HYBRID_PK);
  const sk = id.secret_key();
  // [32 ed_sk][2 u16-LE len][falcon_sk]; FN-DSA-512 sk is 1281 B.
  const falLen = sk[32] | (sk[33] << 8);
  assert.equal(falLen, 1281);
  assert.equal(sk.length, 34 + falLen);
  id.free();
});

test("its signature has the layout the native verifier splits", () => {
  const id = HybridIdentity.generate(new Uint8Array(48).fill(4));
  const msg = new TextEncoder().encode("veil hybrid wire probe");
  const sig = id.sign(msg, new Uint8Array(48).fill(9));
  // [64 ed_sig][2 u16-LE falcon_sig_len][falcon_sig]
  const falLen = sig[64] | (sig[65] << 8);
  assert.equal(sig.length, 66 + falLen);
  // Padded FN-DSA-512 is 666 B and must stay under the native cap of 768.
  assert.equal(falLen, 666);
  assert.ok(falLen <= 768);
  id.free();
});

test("the same seed gives the same identity, a different seed does not", () => {
  const a = HybridIdentity.generate(new Uint8Array(48).fill(5));
  const b = HybridIdentity.generate(new Uint8Array(48).fill(5));
  const c = HybridIdentity.generate(new Uint8Array(48).fill(6));
  assert.deepEqual(a.public_key(), b.public_key());
  assert.notDeepEqual(a.public_key(), c.public_key());
  a.free();
  b.free();
  c.free();
});

test("a short seed is refused rather than padded into a weak key", () => {
  assert.throws(() => HybridIdentity.generate(new Uint8Array(16)));
  const id = HybridIdentity.generate(new Uint8Array(48).fill(7));
  assert.throws(() => id.sign(new Uint8Array(4), new Uint8Array(8)));
  id.free();
});

test("a hybrid identity from a master seed keeps the classical key", () => {
  // 32-byte master seed, as a browser profile seals. The Ed25519 half must be the
  // one the shipped derivation produces, so adding PQ protection does not re-key
  // an identity a peer already pinned.
  const master = new Uint8Array(32).fill(21);
  const id = HybridIdentity.from_master_seed(master, FalconLevel.Five12);
  const pk = id.public_key();
  assert.equal(pk.length, 32 + 897);
  // Same master seed, other level: same classical half, different PQ half.
  const big = HybridIdentity.from_master_seed(master, FalconLevel.Ten24);
  const bigPk = big.public_key();
  assert.equal(bigPk.length, 32 + 1793);
  assert.deepEqual(pk.slice(0, 32), bigPk.slice(0, 32));
  assert.notDeepEqual(pk.slice(32), bigPk.slice(32, 32 + 897));
  // A wrong-length master seed is refused rather than padded.
  assert.throws(() => HybridIdentity.from_master_seed(new Uint8Array(16), FalconLevel.Five12));
  id.free();
  big.free();
});

test("FN-DSA-1024 is offered with its own sizes, not 512 sizes reused", () => {
  const id = HybridIdentity.generate_level(new Uint8Array(48).fill(8), FalconLevel.Ten24);
  // 32 ed + 1793 falcon, from the native producer's fixed layout.
  assert.equal(id.public_key().length, 32 + 1793);
  const sig = id.sign(new TextEncoder().encode("veil 1024"), new Uint8Array(48).fill(9));
  const falLen = sig[64] | (sig[65] << 8);
  assert.equal(sig.length, 66 + falLen);
  assert.ok(falLen <= 1462, "must stay under the native 1024 cap");
  assert.ok(falLen > 666, "1024 signatures are larger than 512 ones");
  // The same seed at the two levels must not give the same key.
  const small = HybridIdentity.generate(new Uint8Array(48).fill(8));
  assert.notDeepEqual(small.public_key(), id.public_key());
  id.free();
  small.free();
});
