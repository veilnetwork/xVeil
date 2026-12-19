import { test } from "node:test";
import assert from "node:assert/strict";
import { contactId } from "../src/invite.js";
import { linkFrames } from "../src/link-frames.js";
import { nativeFrames } from "./camera-fixture.js";

test("Dart QR parts reassemble only a complete, matching, unchanged link grant", () => {
  const invite = "veil:bootstrap?pk=" + Buffer.alloc(32,251).toString("base64") + "&a=ed25519&nc=";
  const src = contactId(invite);
  const grant = "veil:xveil-device?" + new URLSearchParams({
    v:"1", gid:"a".repeat(64), src, invite, mh:"A".repeat(43),
    exp:String(Date.now()+600000), doc:Buffer.alloc(16384,17).toString("base64url"),
  });
  const frames = nativeFrames(grant);
  assert.ok(frames.length > 40);
  const read = linkFrames(src);
  const other = linkFrames("b".repeat(64));
  const corrupted = linkFrames(src);
  const first = {received:1, count:frames.length};
  assert.deepEqual(read(frames.at(-1)), first);
  assert.deepEqual(read(frames.at(-1)), first);
  // A syntactically valid frame from a different sequence cannot contribute.
  const mixed = frames[0].replace(/^veil:link-qr1:(.)/, (_,c) => "veil:link-qr1:" + (c==="f" ? "0" : "f"));
  assert.equal(read(mixed), undefined);
  assert.equal(read(frames[0].replace(/:0:\d+:/, ":0:64:")), undefined);
  assert.equal(read(frames[0].slice(0,-1)), undefined);
  for (const [i,frame] of frames.entries()) {
    assert.equal(other(frame)?.uri, undefined);
    assert.equal(corrupted(i === 1 ? frame.slice(0,-1)+"!" : frame)?.uri, undefined);
  }
  for (const f of frames.slice(1,-1)) assert.equal(read(f)?.uri, undefined);
  assert.deepEqual(read(frames[0]), {uri:grant});
});
