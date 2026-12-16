import { test } from "node:test";
import assert from "node:assert/strict";
import { contactId } from "../src/invite.js";
import { blake3 } from "@noble/hashes/blake3.js";

test("identity-only invites preserve raw + and ignore transport hints", () => {
  for (const [algo, size, marker] of [["ed25519",32],["ed25519+falcon512",929,9],["ed25519+falcon1024",1825,10]]) {
    const key = Buffer.alloc(size, 251);
    if (marker) key[32] = marker;
    const id = Buffer.from(blake3(key)).toString("hex");
    const invite = "veil:bootstrap?pk="+key.toString("base64")+"&a="+algo+"&nc=";
    assert.equal(contactId(id.toUpperCase()), id);
    assert.equal(contactId(invite), id);
    assert.equal(contactId(invite+"&t=ws://localhost"), id);
    for(const bad of [invite+"&pk=",invite.replace("bootstrap","device"),invite.slice(0,-4),
      invite+"&a=ed25519",invite+"!!",invite.replace("pk=","pk=AB"),invite+"&t="+"x".repeat(4096)])
      assert.equal(contactId(bad),"");
  }
});
