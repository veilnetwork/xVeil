import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import init, {verify_device_authority} from "../web/protocol/veil.js";
import { compile } from "../build/web/protocol/space.mjs";

test("device group is bound to the pairing manifest and signed roster", async () => {
  await init({module_or_path:readFileSync("web/protocol/veil_bg.wasm")});
  globalThis.xveilVerifyDeviceAuthority = verify_device_authority;
  const app = await compile(readFileSync("build/web/protocol/space.wasm"));
  (await app.instantiate({})).invokeMain();
  const {m,c} = JSON.parse(execFileSync("dart",["tool/mint_read_bundle.dart","devices"]));
  const pin = Buffer.concat([Buffer.from(m.gid,"hex"),
    createHash("sha256").update(JSON.stringify(m)).digest(), Buffer.alloc(32)]);
  const verify = (rows, member=3, manifest=m, anchor=pin) =>
    globalThis.xveilDeviceRoster(JSON.stringify({m:manifest,c:rows}),
      Uint8Array.from(anchor), new Uint8Array(32).fill(member));
  const active = c.slice(0,2);
  assert.equal(JSON.parse(verify(active)).chain.length,2);
  assert.equal(verify(c), "");
  assert.equal(JSON.parse(verify(c,4)).chain.length,3);
  assert.equal(verify(active,5),"");
  assert.equal(verify([c[1]],4),"");
  assert.equal(verify(active,3,{...m,ts:123}),"");
  const wrong = Buffer.from(pin);
  wrong[32] ^= 1;
  assert.equal(verify(active,3,m,wrong),"");
  assert.equal(verify([{...c[0],sig:c[1].sig},c[1]]),"");
  assert.equal(verify(active,3,m,new Uint8Array()),"");
});
