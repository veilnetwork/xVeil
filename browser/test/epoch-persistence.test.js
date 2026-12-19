// The IndexedDB persistence leg, exercised in a real browser. Node has no IndexedDB,
// so this runs in Chrome against the served build and drives the REAL profile worker.
//
// What it pins: a login writes an epoch checkpoint under its own key, the record opens
// with that profile's checkpoint key, and a second login re-reads it rather than
// starting over. That is the leg the previous commit named as not executed.
import assert from "node:assert/strict";
import { test } from "node:test";
import { execFileSync, spawn } from "node:child_process";
import { readFileSync } from "node:fs";
import { chromium } from "playwright-core";

const root = new URL("../build/web/", import.meta.url).pathname;
const server = spawn("python3", ["-m", "http.server", "8094", "--bind", "127.0.0.1", "--directory", root], { stdio: "ignore" });
await new Promise((r) => setTimeout(r, 2000));
const browser = await chromium.launch({ channel: "chrome", headless: true });

// Drive the worker directly: seed an unmined profile, then log in twice.
//
// The profile is written with create_profile rather than through the worker's create
// path ON PURPOSE: that path mines proof-of-work at the production target, which takes
// minutes and made this test time out under the parallel load of the full suite. The
// subject here is persistence, not PoW, and unlock_profile accepts an unmined record.
const run = `
(async () => {
  const PASSWORD = "epoch persistence probe";
  const proto = await import("./protocol/veil.js");
  await proto.default();
  const record = proto.create_profile(PASSWORD);

  const openDb = () => new Promise((resolve, reject) => {
    const req = indexedDB.open("xveil-browser-test-v1", 1);
    req.onupgradeneeded = () => req.result.createObjectStore("vault");
    req.onsuccess = () => resolve(req.result);
    req.onerror = () => reject(Error("storage"));
  });
  const write = (key, value) => new Promise((resolve, reject) => {
    const db = arguments_db;
    const tx = db.transaction("vault", "readwrite");
    tx.objectStore("vault").put(value, key);
    tx.oncomplete = () => resolve();
    tx.onabort = () => reject(Error("write"));
  });

  const arguments_db = await openDb();
  await write("identity", record);

  const ask = (msg) => new Promise((resolve) => {
    const w = new Worker("./profile-worker.js", { type: "module" });
    const seen = [];
    w.onmessage = ({ data }) => {
      seen.push(data);
      if (data && typeof data === "object" && data.pow) return;
      resolve({ data, seen, close: () => w.terminate() });
    };
    w.onerror = (e) => resolve({ error: String(e.message || e), seen, close: () => w.terminate() });
    w.postMessage(msg);
    setTimeout(() => resolve({ error: "timeout", seen, close: () => w.terminate() }), 120000);
  });

  const readSlot = (key) => new Promise((resolve) => {
    const tx = arguments_db.transaction("vault", "readonly");
    const g = tx.objectStore("vault").get(key);
    tx.oncomplete = () => resolve(g.result ? Array.from(g.result) : null);
    tx.onerror = () => resolve(null);
  });

  const login = { address: "wss://127.0.0.1:1/ws", pin: "0".repeat(64), name: "probe", key: "0".repeat(64) };
  const first = await ask({ password: PASSWORD, login });
  const afterFirst = await readSlot("epoch");
  first.close();
  const second = await ask({ password: PASSWORD, login });
  const afterSecond = await readSlot("epoch");
  second.close();
  const damaged = Uint8Array.from(afterSecond);
  damaged[30] ^= 1;
  await write("epoch", damaged);
  const refused = await ask({ password: PASSWORD, login });
  const unchanged = await readSlot("epoch");
  refused.close();
  arguments_db.close();
  return {
    firstAnswer: typeof first.data === "string" ? first.data.slice(0, 24) : (first.error || "object"),
    secondAnswer: typeof second.data === "string" ? second.data.slice(0, 24) : (second.error || "object"),
    refused: refused.data, unchanged, damaged: Array.from(damaged),
    afterFirst,
    afterSecond,
  };
})()
`;

try {
  const page = await browser.newPage();
  await page.goto("http://127.0.0.1:8094/");
  // Exercise the packaged archive worker, including module loading under the page CSP.
  const archive = execFileSync("dart", ["tool/history_fixture.dart", "files", ...(process.env.XVEIL_FULL_ARCHIVE_TEST ? ["production"] : [])], { encoding: "utf8" });
  const result = await page.evaluate(data => new Promise((resolve, reject) => {
    const worker = new Worker("./history-worker.js", { type: "module" });
    const timer = setTimeout(() => { worker.terminate(); reject(Error("archive timeout")); }, 60000);
    worker.onmessage = e => { clearTimeout(timer); resolve(e.data); };
    worker.onerror = e => { clearTimeout(timer); reject(Error(e.message)); };
    worker.postMessage({ bytes: Uint8Array.from(atob(data), c => c.charCodeAt(0)),
      password: "history-password", owner: "a".repeat(64), peer: "b".repeat(64) });
  }), archive);
  const rows=JSON.parse(result);
  assert.deepEqual(rows[0], { b: "visible", s: 1, mine: false });
  assert.equal(rows.length,5);
  await page.waitForFunction(()=>typeof globalThis.saveVeilFile==="function");
  const download=page.waitForEvent("download");
  await page.evaluate(({name,data})=>globalThis.saveVeilFile(name,data),rows[1].file);
  const received=await download;
  assert.equal(received.suggestedFilename(),"пример.bin");
  assert.deepEqual(readFileSync(await received.path()),Buffer.from(Array.from({length:8193},(_,i)=>i%251)));
  console.log("Archived attachment downloaded intact from the packaged worker");
  const out = await page.evaluate(run);
  // A checkpoint exists after the first login: 24-byte body plus a 32-byte tag.
  assert.ok(Array.isArray(out.afterFirst), "a checkpoint was written: " + JSON.stringify(out).slice(0, 300));
  assert.equal(out.afterFirst.length, 56);
  // The second login re-read it rather than starting over. Elapsed may accrue, so the
  // epoch field (first 8 bytes, little endian) must not go backwards.
  assert.ok(Array.isArray(out.afterSecond), "the checkpoint survived the second login");
  const epochOf = (b) => b.slice(0, 8).reduce((a, v, i) => a + (BigInt(v) << BigInt(8 * i)), 0n);
  assert.ok(epochOf(out.afterSecond) >= epochOf(out.afterFirst), "the epoch never goes backwards");
  assert.equal(out.refused, "epoch:refused");
  assert.deepEqual(out.unchanged, out.damaged);
  console.log("epoch persistence: written on login, re-read on the next one, epoch monotonic");
} finally {
  await browser.close();
  server.kill();
}
