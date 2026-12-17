// The browser's admission verifier against certificates minted by the SHIPPED native
// encoder.
//
// admission.test.js mints independently in JS, which shows the two agree with each
// other. This uses bytes produced by veil_identity::network_cert::encode_cert_blob -
// the actual native producer, which is compiled out on wasm and so can only run
// natively. Regenerate with:
//   cargo run --release --example mint_membership_cert > test/fixtures/membership-certs.jsonl
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFile } from "node:fs/promises";
import init, { Admission, verify_admission, admission_is_admin } from "../web/protocol/veil.js";

await init({
  module_or_path: await readFile(new URL("../web/protocol/veil_bg.wasm", import.meta.url)),
});

const raw = await readFile(new URL("./fixtures/membership-certs.jsonl", import.meta.url), "utf8");
const cases = new Map(
  raw.trim().split("\n").map((l) => {
    const d = JSON.parse(l);
    return [d.name, d];
  }),
);
assert.equal(cases.size, 4, "the fixture carries all four cases");

const bytes = (b64) => new Uint8Array(Buffer.from(b64, "base64"));
const hex = (h) => new Uint8Array(Buffer.from(h, "hex"));

function check(c, over = {}) {
  return verify_admission(
    over.blob ?? bytes(c.blob),
    over.network ?? hex(c.network),
    c.ownerAlgo,
    over.owner ?? bytes(c.ownerPubKey),
    over.member ?? hex(c.member),
    BigInt(over.now ?? c.now),
  );
}

test("native-minted certificates are admitted by the wasm verifier", () => {
  for (const name of ["valid", "no_expiry", "admin"]) {
    const c = cases.get(name);
    assert.equal(check(c), Admission.Admitted, name);
  }
  // The admin flag is inside the signed body, so it survives and is readable.
  assert.equal(admission_is_admin(bytes(cases.get("admin").blob)), true);
  assert.equal(admission_is_admin(bytes(cases.get("valid").blob)), false);
});

test("a native-minted expired certificate is refused for its date alone", () => {
  const c = cases.get("expired");
  assert.equal(check(c), Admission.OutOfDate);
  // The same encoder's VALID certificate is admitted now and refused once its own
  // expiry has passed, so the refusal is about the date, not the encoding. (Going
  // back before issuance would also be refused - not-yet-valid - which is why this
  // moves forward rather than backward.)
  const v = cases.get("valid");
  assert.equal(check(v), Admission.Admitted);
  assert.equal(check(v, { now: c.now + 7200 }), Admission.OutOfDate);
});

test("the authority and the named member are enforced on native bytes", () => {
  const c = cases.get("valid");
  assert.equal(check(c, { member: hex("09".repeat(32)) }), Admission.WrongMember);
  assert.equal(check(c, { network: hex("09".repeat(32)) }), Admission.WrongNetwork);
  assert.equal(check(c, { owner: bytes(cases.get("valid").blob).slice(85, 117) }), Admission.BadSignature);
  // Promoting oneself to admin breaks the owner signature.
  const promoted = bytes(c.blob);
  promoted[81] ^= 1;
  assert.equal(check(c, { blob: promoted }), Admission.BadSignature);
});
