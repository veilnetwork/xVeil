import test from "node:test";
import assert from "node:assert/strict";
import { valid, label, query } from "../src/discovery.js";
import { endpoint } from "../src/tunnel.js";
import fixture from "./fixture.json" with { type: "json" };
import { WebSocketServer } from "ws";
import { once } from "node:events";

test("native Veil event, key separation, tamper, expiration", () => {
  const d = label("testnet", "ключ");
  assert.equal(d, fixture.tags[0][1]);
  assert.ok(valid(fixture, d, 1700000000));
  assert.ok(!valid(fixture, d, 1700000300));
  assert.ok(!valid(fixture, label("testnet"), 1700000000));
  assert.ok(
    !valid(
      { ...fixture, content: "wss://other.trycloudflare.com/ws" },
      d,
      1700000000,
    ),
  );
  assert.throws(() => label("invalid-"));
});
test("extract only Quick Tunnel host", () => {
  assert.equal(
    endpoint("|  https://sample-host.trycloudflare.com  |"),
    fixture.content,
  );
  for (const bad of [
    "foo.trycloudflare.com.evil",
    "evil@foo.trycloudflare.com",
    "foo.trycloudflare.com:90",
    "foo.trycloudflare.com/path",
  ])
    assert.equal(endpoint("https://" + bad), null);
});
test("relay subscription filters by label and ignores unrelated events", async (t) => {
  const relay = new WebSocketServer({ port: 0, host: "127.0.0.1" });
  t.after(() => relay.close());
  await once(relay, "listening");
  const d = fixture.tags[0][1];
  relay.on("connection", (ws) =>
    ws.on("message", (data) => {
      const [type, id, filter] = JSON.parse(data);
      assert.equal(type, "REQ");
      assert.deepEqual(filter["#d"], [d]);
      ws.send(JSON.stringify(["EVENT", "other", {}]));
      ws.send(JSON.stringify(["EVENT", id, fixture]));
      ws.send(JSON.stringify(["EOSE", id]));
    }),
  );
  assert.deepEqual(await query("ws://127.0.0.1:" + relay.address().port, d), [
    fixture,
  ]);
});

import { supervise } from "../src/tunnel.js";
import { PassThrough } from "node:stream";
import { EventEmitter } from "node:events";
import { mkdtempSync, existsSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { setTimeout as delay } from "node:timers/promises";

test("rotated tunnel replaces a verified endpoint, exit clears the lease", async (t) => {
  const dir = mkdtempSync(tmpdir() + "/veil-lease-");
  const file = dir + "/wss";
  const child = Object.assign(new EventEmitter(), {
    stderr: new PassThrough(),
    stdout: new PassThrough(),
    kill() {
      this.emit("exit");
    },
  });
  const stop = supervise(file, {
    start: () => child,
    verify: async () => true,
    initialDelay: 0,
  });
  t.after(() => {
    stop();
    rmSync(dir, { recursive: true });
  });
  child.stderr.write("https://sample-");
  child.stderr.write("host.trycloudflare.com\n");
  await delay(15);
  assert.equal(readFileSync(file, "utf8"), fixture.content);
  child.stdout.write("https://new.trycloudflare.com\n");
  assert.ok(!existsSync(file));
  await delay(15);
  assert.equal(readFileSync(file, "utf8"), "wss://new.trycloudflare.com/ws");
  stop();
  assert.ok(!existsSync(file));
});
