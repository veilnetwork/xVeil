import { test } from "node:test";
import assert from "node:assert/strict";
import { contactId, linkDocument, linkGrant } from "../src/invite.js";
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

test("manual grants bind both identity fields and expire at the deadline", () => {
  const invite = "veil:bootstrap?pk="+Buffer.alloc(32,251).toString("base64")+"&a=ed25519&nc=";
  const id = contactId(invite);
  const other = "a".repeat(64);
  const params = new URLSearchParams({v:"1", gid:other, src:id, invite,
    mh:"A".repeat(43), exp:"1800000000000", doc:"AQI"});
  const token = "veil:xveil-device?"+params;
  const now = 1799999999999;
  assert.deepEqual(linkDocument(token,id,now),Uint8Array.of(1,2));
  const source="bc".repeat(32);
  const grant=linkGrant(token+"&sd="+source,id,now);
  assert.equal(Buffer.from(grant.pin).toString("hex"),other+"00".repeat(32)+source);
  assert.equal(linkGrant(token+"&sd=bad",id,now),undefined);
  assert.equal(linkGrant(token.replace("A".repeat(43),"A".repeat(42)+"B"),id,now),undefined);
  assert.equal(linkDocument(token,id,now+1),undefined);
  assert.equal(linkDocument(token,other,now),undefined);
  for(const bad of [token+"&doc=AQI",token+"&to="+id,token.replace("v=1","v=2"),
    token.replace("src="+id,"src="+other),token.replace("doc=AQI","doc="+ "A".repeat(21847))])
    assert.equal(linkDocument(bad,id,now),undefined);
  params.set("src",other);
  assert.equal(linkDocument("veil:xveil-device?"+params,other,now),undefined);
});
