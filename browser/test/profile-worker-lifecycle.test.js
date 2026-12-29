import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import vm from "node:vm";

// Run the actual worker with controllable timers and deferred storage. Keep
// its message and network callbacks around after close to exercise late work.
const source = readFileSync(new URL("../web/profile-worker.js", import.meta.url), "utf8")
  .replace(/^import .*$/m, "")
  .replace('import("./protocol/space.mjs")', 'Promise.reject(Error("optional"))')
  .replace('import("./discovery.js")', 'Promise.resolve()');

async function login() {
  const events = [];
  let resolveSave;
  const save = new Promise(resolve => { resolveSave = resolve; });
  let now = 0;
  let expire, tick, notify;
  const credential = {
    expires: () => 4000n,
    free: () => events.push("credential"),
    rotate_mailbox: () => { events.push("rotate"); return true; },
  };
  const ctx = {
    init: async () => {}, Uint8Array, Date: { now: () => 0 },
    performance: { now: () => now },
    postMessage: value => events.push(value),
    close: () => events.push("closed"),
    stopVeil: () => events.push("stop"),
    resumeVeilNetwork: () => events.push("resume"),
    startVeil: (...args) => { notify = args[4]; },
    setTimeout: fn => { expire = fn; }, clearTimeout() {},
    setInterval: fn => { tick = fn; }, clearInterval() {},
    advance_checkpoint: () => new Uint8Array([1]), checkpoint_epoch: () => 1,
    MonotonicClock: class {
      elapsed_secs() { return 1; }
      free() { events.push("clock"); }
    },
    unlock_profile: () => ({
      id: () => new Uint8Array(32), checkpoint_key: () => new Uint8Array(32),
      delegate_from_checkpoint: () => credential, device_group_pin() {}, free() {},
    }),
    db: { close: () => events.push("db") }, save,
  };
  ctx.self = ctx;
  vm.runInNewContext(source + `
    database = async () => db;
    access = async () => new Uint8Array([0]);
    checkpoint = async (_, key, prev) => prev ? save :
      { sealed: new Uint8Array([0]), epoch: 0 };
  `, ctx);
  await ctx.onmessage({data: {login: {}}});
  assert.equal(events.shift().connecting, true);
  return {events, expire, tick, notify, resolveSave, message: ctx.onmessage,
    deadline() { now = 3600001; }};
}

test("expiry owns cleanup once even if callbacks and a checkpoint overlap", async () => {
  const w = await login();
  w.message({data: "network-restored"});
  const pending = w.tick();
  w.deadline();
  w.notify("online");
  w.expire();
  w.message({data: "network-restored"});
  w.resolveSave({refused:false});
  await pending;
  for (const event of ["resume","stop","clock","credential","expired","closed","db"]) {
    assert.equal(w.events.filter(x => x === event).length, 1, event);
  }
  assert.ok(!w.events.includes("rotate"));
});

test("checkpoint refusal ends the session before a network restore", async () => {
  const w = await login();
  w.resolveSave({refused:true});
  await w.tick();
  w.message({data:"network-restored"});
  w.notify("online");
  w.expire();
  assert.ok(w.events.includes("epoch:refused"));
  assert.ok(w.events.includes("closed"));
  assert.ok(!w.events.includes("resume"));
  assert.ok(!w.events.includes("expired"));
});
