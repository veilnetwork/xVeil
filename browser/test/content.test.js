import { conversation } from "../src/chat.js";
import { manifest, validate } from "../src/content.js";
import test from "node:test";
import assert from "node:assert/strict";
const peer = "b".repeat(64);
const sample = Buffer.alloc(270017, 0x33);

function side() {
  const files = new Map(),
    frames = [],
    events = [];
  const chat = conversation(
    peer,
    (_, b) => frames.push(JSON.parse(new TextDecoder().decode(b))),
    (e) => events.push(e),
    { accepted: true },
    {
      stageFile: (k, d) => (d ? files.set(k, d) : files.delete(k)),
      readFile: (k) => files.get(k),
    },
  );
  return {
    files,
    frames,
    chat,
    events,
    rx: (f) => chat.receive(new TextEncoder().encode(JSON.stringify(f))),
  };
}
test("manifest binds name, geometry, hashes and limits", () => {
  const m = manifest("тест.bin", sample, "a", 1);
  assert.equal(validate(m).id, m.id);
  for (const change of [
    { size: 1 },
    { ps: 0 },
    { name: "other" },
    { cb: 0 },
    { cb: 4097 },
    { ph: m.ph.slice(64) },
    { name: "../bad" },
    { size: 2 ** 40 },
  ]) {
    assert.equal(validate({ ...m, ...change }), undefined);
  }
});
test("no unsolicited download, corrupt piece is retried and all bytes verified", async () => {
  const a = side(),
    b = side();
  assert.ok(
    a.chat.action(
      peer,
      "offer",
      JSON.stringify({ name: "тест.bin", data: sample.toString("base64") }),
    ),
  );
  const offer = a.frames.shift(),
    id = JSON.parse(offer.b).mid;
  assert.ok(b.rx(offer));
  assert.deepEqual(
    b.frames.map((f) => f.t),
    [5],
  );
  assert.equal(b.files.size, 0);
  assert.ok(b.chat.action(peer, "fetch", id));
  b.frames.shift();
  for (let cycle = 0; cycle < 9; cycle++) {
    const request = b.frames.shift();
    assert.equal(request.t, 15);
    a.rx(request);
    while (a.chat.active()) await a.chat.pump();
    assert.equal(a.frames.length, cycle === 8 ? 2 : 16);
    if (!cycle) {
      const f = a.frames[0],
        x = JSON.parse(f.b);
      x.d = "A" + x.d.slice(1);
      f.b = JSON.stringify(x);
    }
    for (const f of a.frames.splice(0).reverse()) b.rx(f);
    if (cycle === 3) {
      assert.equal(b.files.size, 0);
      await b.chat.pump();
    }
    await new Promise((resolve) => setTimeout(resolve, 160));
  }
  assert.deepEqual(Buffer.from((await b.chat.save(id)).bytes), sample);
  assert.equal(b.files.size, 1);
  assert.equal(b.chat.active(), false);
});
test("an echoed offer cannot replace the sender's saved file", async () => {
  const a = side();
  a.chat.action(
    peer,
    "offer",
    JSON.stringify({ name: "local.bin", data: sample.toString("base64") }),
  );
  const offer = a.frames.shift(),
    id = JSON.parse(offer.b).mid;
  assert.equal(a.rx(offer), false);
  assert.equal(a.chat.action(peer, "fetch", id), false);
  assert.equal(JSON.parse(a.chat.snapshot()).lines.length, 1);
  assert.deepEqual(Buffer.from((await a.chat.save(id)).bytes), sample);
});

test("offers cover the first byte above inline and the exact 16 MiB ceiling", () => {
  const max = 16 * 1024 * 1024;
  for (const size of [128 * 1024 + 1, max]) {
    const sender = side();
    const data = Buffer.alloc(size, 0x37).toString("base64");
    assert.ok(sender.chat.action(peer, "offer", JSON.stringify({name:"x", data})));
    const offer = JSON.parse(sender.frames[0].b);
    assert.equal(offer.size, size);
    assert.equal(validate(offer).id, offer.id);
  }
  assert.equal(manifest("x", Buffer.alloc(max + 1), "a", 1, 524288), undefined);
});
