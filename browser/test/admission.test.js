// Private-network admission, verified by the real wasm module in node. The browser
// used to refuse any HELLO carrying a certificate, so a private network was simply
// unreachable; these pin that a genuinely owner-signed certificate is admitted and
// that the checks which matter are not skipped.
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFile } from "node:fs/promises";
import { ed25519 } from "@noble/curves/ed25519.js";
import init, { Admission, verify_admission, admission_is_admin } from "../web/protocol/veil.js";

await init({
  module_or_path: await readFile(new URL("../web/protocol/veil_bg.wasm", import.meta.url)),
});

const NOW = 1_800_000_000n;
const ED25519_CERT_ALGO = 1; // cert wire discriminant, not the document numbering

function be64(n) {
  const out = new Uint8Array(8);
  let v = BigInt(n);
  for (let i = 7; i >= 0; i--) {
    out[i] = Number(v & 0xffn);
    v >>= 8n;
  }
  return out;
}

// The canonical body the owner signs, per veil-identity/src/network_cert.rs:131.
function body({ version, network, member, issued, until, admin, algo }) {
  const out = new Uint8Array(83);
  out[0] = version;
  out.set(network, 1);
  out.set(member, 33);
  out.set(be64(issued), 65);
  out.set(be64(until), 73);
  out[81] = admin ? 1 : 0;
  out[82] = algo;
  return out;
}

function mint(sk, fields) {
  const b = body(fields);
  const sig = ed25519.sign(b, sk);
  const out = new Uint8Array(85 + sig.length);
  out.set(b, 0);
  out[83] = (sig.length >> 8) & 0xff;
  out[84] = sig.length & 0xff;
  out.set(sig, 85);
  return out;
}

const sk = new Uint8Array(32).fill(7);
const pk = ed25519.getPublicKey(sk);
const network = new Uint8Array(32).fill(1);
const member = new Uint8Array(32).fill(2);
const base = {
  version: 1,
  network,
  member,
  issued: NOW,
  until: NOW + 3600n,
  admin: false,
  algo: ED25519_CERT_ALGO,
};

test("an owner-signed certificate admits the member it names", () => {
  const blob = mint(sk, base);
  assert.equal(
    verify_admission(blob, network, ED25519_CERT_ALGO, pk, member, NOW),
    Admission.Admitted,
  );
  // No expiry is the owner's explicit choice, not a missing field.
  const forever = mint(sk, { ...base, until: 0n });
  assert.equal(
    verify_admission(forever, network, ED25519_CERT_ALGO, pk, member, NOW),
    Admission.Admitted,
  );
});

test("another owner, network or member is refused", () => {
  const blob = mint(sk, base);
  const otherPk = ed25519.getPublicKey(new Uint8Array(32).fill(8));
  assert.equal(
    verify_admission(blob, network, ED25519_CERT_ALGO, otherPk, member, NOW),
    Admission.BadSignature,
  );
  assert.equal(
    verify_admission(blob, new Uint8Array(32).fill(9), ED25519_CERT_ALGO, pk, member, NOW),
    Admission.WrongNetwork,
  );
  // A valid certificate for ANOTHER member of the same network must not admit
  // this peer. The shipped verifier does not make this check.
  assert.equal(
    verify_admission(blob, network, ED25519_CERT_ALGO, pk, new Uint8Array(32).fill(9), NOW),
    Admission.WrongMember,
  );
});

test("expiry and self-promotion are refused", () => {
  const expired = mint(sk, { ...base, until: NOW - 1n });
  assert.equal(
    verify_admission(expired, network, ED25519_CERT_ALGO, pk, member, NOW),
    Admission.OutOfDate,
  );
  const promoted = mint(sk, base);
  promoted[81] ^= 1;
  assert.equal(
    verify_admission(promoted, network, ED25519_CERT_ALGO, pk, member, NOW),
    Admission.BadSignature,
  );
  const realAdmin = mint(sk, { ...base, admin: true });
  assert.equal(
    verify_admission(realAdmin, network, ED25519_CERT_ALGO, pk, member, NOW),
    Admission.Admitted,
  );
  assert.equal(admission_is_admin(realAdmin), true);
  assert.equal(admission_is_admin(mint(sk, base)), false);
});

test("malformed blobs and unverifiable owner algorithms are refused", () => {
  const blob = mint(sk, base);
  assert.equal(
    verify_admission(blob.slice(0, 40), network, ED25519_CERT_ALGO, pk, member, NOW),
    Admission.Malformed,
  );
  const stretched = new Uint8Array(blob.length + 4);
  stretched.set(blob, 0);
  assert.equal(
    verify_admission(stretched, network, ED25519_CERT_ALGO, pk, member, NOW),
    Admission.Malformed,
  );
  // Pure Falcon-512 owner (wire 2) has no wasm verifier: refused explicitly rather
  // than assumed good.
  assert.equal(
    verify_admission(blob, network, 2, pk, member, NOW),
    Admission.UnsupportedOwnerAlgo,
  );
});
