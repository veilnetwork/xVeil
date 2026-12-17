// The hybrid path must be reachable from the page, not only from Rust. These run
// the real wasm module in node: a profile delegates under a hybrid master, the
// proof carries the hybrid algorithm, and the address differs from the plain one.
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFile } from "node:fs/promises";
import init, {
  FalconLevel,
  create_profile,
  unlock_profile,
} from "../web/protocol/veil.js";

await init({
  module_or_path: await readFile(new URL("../web/protocol/veil_bg.wasm", import.meta.url)),
});

const PASSWORD = "correct horse battery staple";
const NOW = 1_700_000_000n;

function openProfile() {
  const record = create_profile(PASSWORD);
  const profile = unlock_profile(PASSWORD, record);
  assert.ok(profile, "profile must open");
  return profile;
}

test("a profile can present itself under a hybrid master", () => {
  const p = openProfile();
  const plain = p.delegate(NOW);
  const hybrid = p.delegate_hybrid(NOW, FalconLevel.Five12);
  // Algorithm ids from veil-proto/src/identity_document.rs: Ed25519 is 0,
  // Ed25519+Falcon512 hybrid is 3, Ed25519+Falcon1024 hybrid is 4.
  assert.equal(plain.master_algo(), 0);
  assert.equal(hybrid.master_algo(), 3);
  const plainId = plain.node_id();
  const hybridId = hybrid.node_id();
  assert.equal(plainId.length, 32);
  assert.equal(hybridId.length, 32);
  // Opt-in changes the address: node_id is blake3 of the master PUBLIC key, and a
  // hybrid key is 929 bytes rather than 32.
  assert.notDeepEqual(plainId, hybridId);
  plain.free();
  hybrid.free();
  p.free();
});

test("both levels are offered and give different addresses", () => {
  const p = openProfile();
  const a = p.delegate_hybrid(NOW, FalconLevel.Five12);
  const b = p.delegate_hybrid(NOW, FalconLevel.Ten24);
  assert.equal(a.master_algo(), 3);
  assert.equal(b.master_algo(), 4);
  assert.notDeepEqual(a.node_id(), b.node_id());
  a.free();
  b.free();
  p.free();
});

test("the same profile delegates reproducibly at one level", () => {
  const record = create_profile(PASSWORD);
  const first = unlock_profile(PASSWORD, record);
  const second = unlock_profile(PASSWORD, record);
  const a = first.delegate_hybrid(NOW, FalconLevel.Five12);
  const b = second.delegate_hybrid(NOW, FalconLevel.Five12);
  assert.deepEqual(a.node_id(), b.node_id());
  a.free();
  b.free();
  first.free();
  second.free();
});
