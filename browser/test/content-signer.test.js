// The content-request signer, driven through the real wasm module in node.
//
// The native authorizer verifies a plain signature over the canonical bytes
// (group_content.dart:214-238 takes a verify callback with no domain prefix), so this
// must not reuse sign_channel_message, which demands a channel-message prefix.
//
// Without a live direct session nothing is signed, so the shape rules are covered
// natively; here the wasm boundary is checked: the export exists, refuses a malformed
// ask rather than throwing, and never returns a short signature.
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFile } from "node:fs/promises";
import init, { Probe } from "../web/protocol/veil.js";

await init({
  module_or_path: await readFile(new URL("../web/protocol/veil_bg.wasm", import.meta.url)),
});

const NOW = 1_700_000_000n;

test("the signer is exported and refuses without a live session", () => {
  const probe = new Probe("11".repeat(32));
  assert.equal(typeof probe.sign_content_request, "function");
  const pk = probe.channel_public_key();
  assert.equal(pk.length, 32);
  const ask = new TextEncoder().encode(
    JSON.stringify({
      gid: "02".repeat(32),
      cid: "03".repeat(32),
      req: "00".repeat(32),
      n: "0a".repeat(12),
      ts: 5,
    }),
  );
  // No direct session: undefined, not a signature and not a throw.
  const out = probe.sign_content_request(ask, NOW);
  assert.ok(out === undefined || out === null, "nothing may be signed without a session");
  // A malformed body is refused the same way.
  const bad = probe.sign_content_request(new TextEncoder().encode("not json"), NOW);
  assert.ok(bad === undefined || bad === null);
  probe.free();
});
