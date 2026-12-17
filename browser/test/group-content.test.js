// The admission half of a group content fetch: scope before send, rollback on failure,
// and the request body the native codec parses. The piece transport itself is already
// content.js's, so it is not re-tested here.
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFile } from "node:fs/promises";
import { ed25519 } from "@noble/curves/ed25519.js";
import init, { content_request } from "../web/protocol/veil.js";
import { groupPullScope, requestGroupContent } from "../src/group-content.js";

await init({
  module_or_path: await readFile(new URL("../web/protocol/veil_bg.wasm", import.meta.url)),
});

const raw = await readFile(new URL("./fixtures/content-request.jsonl", import.meta.url), "utf8");
const cases = raw.trim().split("\n").map((l) => JSON.parse(l));
const plain = cases.find((c) => c.name === "plain");
const scoped = cases.find((c) => c.name === "scoped");

const SK = new Uint8Array(32).fill(7);
const PK = ed25519.getPublicKey(SK);
const HOLDER = "05".repeat(32);
const canonical = (...a) => content_request(...a);
const sign = (bytes) => ed25519.sign(new TextEncoder().encode(bytes), SK);

function send(c, over = {}) {
  const scope = over.scope ?? groupPullScope();
  const written = [];
  const ok = requestGroupContent({
    gid: c.gid,
    cid: c.cid,
    requester: c.requester,
    nonce: c.nonce,
    tsMs: BigInt(c.ts),
    channelId: c.channelId ?? undefined,
    channelEpoch: c.channelEpoch == null ? undefined : BigInt(c.channelEpoch),
    pubKey: PK,
    canonical,
    sign,
    holder: HOLDER,
    scope,
    write: over.write ?? ((f) => { written.push(f); return true; }),
    now: 1000,
  });
  return { ok, scope, written };
}

test("the scope is open before the request is written, as the native sender does", () => {
  const scope = groupPullScope();
  const seen = [];
  let openAtWrite;
  const { ok } = send(plain, {
    scope,
    write: (f) => {
      openAtWrite = scope.allowed(HOLDER, plain.cid, 1000);
      seen.push(f);
      return true;
    },
  });
  assert.equal(ok, true);
  assert.equal(openAtWrite, true, "the answer must be admitted the moment we ask");
  assert.equal(seen.length, 1);
  assert.equal(seen[0].t, 26);
  assert.equal(seen[0].v, 2);
});

test("the body is what the shipped codec parses, and the signature verifies", () => {
  for (const c of cases) {
    const { written } = send(c);
    const body = JSON.parse(written[0].b);
    assert.equal(body.gid, c.gid);
    assert.equal(body.cid, c.cid);
    assert.equal(body.req, c.requester);
    assert.equal(body.n, c.nonce);
    assert.equal(body.ts, c.ts);
    if (c.channelId == null) {
      assert.equal("chid" in body, false);
      assert.equal("cep" in body, false);
    } else {
      assert.equal(body.chid, c.channelId);
      assert.equal(body.cep, c.channelEpoch);
    }
    const sig = new Uint8Array(Buffer.from(body.sig, "base64"));
    const apk = new Uint8Array(Buffer.from(body.apk, "base64"));
    assert.deepEqual(apk, PK);
    // The signed bytes are the producer's canonical form, already pinned elsewhere.
    const canonicalBytes = new TextEncoder().encode(
      Buffer.from(c.canonical, "base64").toString("utf8"),
    );
    assert.equal(ed25519.verify(sig, canonicalBytes, apk, { zip215: false }), true);
  }
});

test("a refused send leaves no admission behind", () => {
  const { ok, scope } = send(plain, { write: () => false });
  assert.equal(ok, false);
  assert.equal(scope.allowed(HOLDER, plain.cid, 1000), false);
  assert.equal(scope.size(), 0);
});

test("an incomplete scope or a bad signature is refused before any write", () => {
  let writes = 0;
  const write = () => { writes++; return true; };
  const bad = send({ ...scoped, channelEpoch: null }, { write });
  assert.equal(bad.ok, false);
  assert.equal(writes, 0);
  const shortSig = send(plain, { write });
  assert.equal(shortSig.ok, true);
  void shortSig;
  const scope = groupPullScope();
  const ok = requestGroupContent({
    gid: plain.gid, cid: plain.cid, requester: plain.requester, nonce: plain.nonce,
    tsMs: BigInt(plain.ts), pubKey: PK, canonical,
    sign: () => new Uint8Array(63),
    holder: HOLDER, scope, write, now: 1000,
  });
  assert.equal(ok, false);
  assert.equal(scope.size(), 0);
});

test("a lease expires and the map stays bounded", () => {
  const scope = groupPullScope();
  scope.open(HOLDER, plain.cid, 0);
  assert.equal(scope.allowed(HOLDER, plain.cid, 10 * 60 * 1000 - 1), true);
  assert.equal(scope.allowed(HOLDER, plain.cid, 10 * 60 * 1000), false);
  for (let i = 0; i < 300; i++) scope.open(HOLDER, String(i).padStart(64, "0"), 1000);
  assert.ok(scope.size() <= 256);
});
