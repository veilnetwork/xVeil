// The device-local epoch scheme, driven through the real wasm module in node.
// The native rule: the first checkpoint preserves the epoch, only observed elapsed
// advances it, advancement is monotonic, and a bad tag is refused rather than
// repaired from a calendar.
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFile } from "node:fs/promises";
import init, {
  MonotonicClock,
  seal_checkpoint,
  advance_checkpoint,
  checkpoint_epoch,
} from "../web/protocol/veil.js";

await init({
  module_or_path: await readFile(new URL("../web/protocol/veil_bg.wasm", import.meta.url)),
});

const KEY = new Uint8Array(32).fill(7);
const PERIOD = 8 * 24 * 3600;
const MIN_PERIOD = 7 * 24 * 3600 + 7 * 3600;

test("the first checkpoint preserves the epoch it was given", () => {
  const sealed = seal_checkpoint(3n, 100n, BigInt(PERIOD), KEY);
  assert.equal(checkpoint_epoch(sealed, KEY), 3n);
});

test("only observed elapsed advances it, and several periods may pass at once", () => {
  const sealed = seal_checkpoint(0n, 0n, BigInt(PERIOD), KEY);
  // One second short of the period: still the same epoch.
  const near = advance_checkpoint(sealed, BigInt(PERIOD - 1), BigInt(PERIOD), KEY);
  assert.equal(checkpoint_epoch(near, KEY), 0n);
  // Three periods and a bit: epoch 3, and the remainder is carried.
  const crossed = advance_checkpoint(sealed, BigInt(PERIOD * 3 + 5), BigInt(PERIOD), KEY);
  assert.equal(checkpoint_epoch(crossed, KEY), 3n);
  // No observed time changes nothing.
  const idle = advance_checkpoint(crossed, 0n, BigInt(PERIOD), KEY);
  assert.equal(checkpoint_epoch(idle, KEY), 3n);
});

test("a short or changed period is refused, not clamped", () => {
  assert.throws(() => seal_checkpoint(0n, 0n, 3600n, KEY));
  const sealed = seal_checkpoint(0n, 0n, BigInt(PERIOD), KEY);
  assert.throws(() => advance_checkpoint(sealed, 10n, BigInt(PERIOD + 1), KEY));
  // The floor itself is accepted.
  assert.ok(seal_checkpoint(0n, 0n, BigInt(MIN_PERIOD), KEY));
});

test("a tampered checkpoint is refused and there is no calendar fallback", () => {
  const sealed = seal_checkpoint(2n, 42n, BigInt(PERIOD), KEY);
  const body = new Uint8Array(sealed);
  body[0] ^= 1;
  assert.throws(() => checkpoint_epoch(body, KEY));
  const tag = new Uint8Array(sealed);
  tag[tag.length - 1] ^= 1;
  assert.throws(() => checkpoint_epoch(tag, KEY));
  assert.throws(() => checkpoint_epoch(sealed, new Uint8Array(32).fill(8)));
  assert.throws(() => checkpoint_epoch(sealed.slice(0, 30), KEY));
});

test("the monotonic clock advances and is not a wall calendar", () => {
  const clock = new MonotonicClock();
  const first = clock.elapsed_secs();
  // Busy-wait briefly so at least the reading is stable and non-decreasing.
  const until = Date.now() + 20;
  while (Date.now() < until) {}
  const second = clock.elapsed_secs();
  assert.ok(second >= first, "monotonic readings never go backwards");
  clock.free();
});
