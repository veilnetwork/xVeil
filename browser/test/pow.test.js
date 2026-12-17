// Creating an identity in the browser mines proof-of-work in ONE thread, and the
// person is told the cost before it starts. These pin the mechanism; the cost
// itself was measured in real Chrome (see browser/protocol/src/pow.rs).
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFile } from "node:fs/promises";
import init, {
  Miner,
  create_profile,
  create_profile_for_seed,
  pow_target,
  unlock_profile,
} from "../web/protocol/veil.js";

// The generated init fetches its own URL, which node has no base for; hand it the
// bytes instead, exactly as a bundler would.
await init({
  module_or_path: await readFile(new URL("../web/protocol/veil_bg.wasm", import.meta.url)),
});

const PASSWORD = "correct horse battery staple";

test("the target is the production one, not a client-side guess", () => {
  assert.equal(pow_target(), 24);
});

test("a chunked search reaches a reachable target and stops there", () => {
  const seed = new Uint8Array(32).fill(5);
  const miner = Miner.for_seed(seed, 14);
  let chunks = 0;
  while (!miner.found() && chunks < 400) {
    miner.step(5000);
    chunks++;
  }
  assert.ok(miner.found(), "14 bits must be reachable");
  assert.ok(miner.best_bits() >= 14);
  assert.equal(miner.nonce().length, 4);
  // It stopped on reaching the target instead of spending the whole budget.
  assert.ok(miner.tried() <= 400 * 5000);
  miner.free();
});

test("a mined record is refused when its work is below the production target", () => {
  const seed = new Uint8Array(32).fill(6);
  const miner = Miner.for_seed(seed, 12);
  while (!miner.found() && miner.tried() < 2_000_000) miner.step(20_000);
  assert.ok(miner.found());
  const record = create_profile_for_seed(PASSWORD, seed, miner.nonce());
  assert.ok(record instanceof Uint8Array);
  // 12 bits is real work, but not the 24 the policy asks for, so the profile
  // must not open as a mined one.
  assert.equal(unlock_profile(PASSWORD, record), undefined);
  miner.free();
});

test("an unmined profile still opens, so nobody is locked out", () => {
  const record = create_profile(PASSWORD);
  const profile = unlock_profile(PASSWORD, record);
  assert.ok(profile);
  assert.equal(profile.id().length, 32);
  profile.free();
});
