import test from "node:test";
import assert from "node:assert/strict";
import { resumeChats } from "../src/resume-chats.js";

const chat = (peer, accepted = true) => [peer, {chat:{accepted}}];
const cooldown = new Map();

test("only accepted chats from this login can resume and explicit selection wins", () => {
  const q = resumeChats();
  q.disconnected([chat("open"), chat("quiet"), chat("unknown", false)], 63);
  assert.equal(q.size, 2);
  assert.equal(q.next(true, "open", cooldown), "quiet");
  assert.equal(q.size, 1);
  assert.equal(resumeChats().size, 0);
  q.verified("quiet");
  assert.equal(q.size, 0);
});

test("cancelled lookups survive another disconnect, without evicting open dialogs", () => {
  const q = resumeChats();
  q.disconnected([chat("a"), chat("b")], 2);
  for (let i=0; i<5; i++) assert.equal(q.next(true, null, cooldown), "a");
  q.disconnected([chat("c")], 2);
  assert.equal(q.next(true, null, cooldown), "b");
  q.verified("b");
  assert.equal(q.next(true, null, cooldown), "c");
  assert.equal(q.next(false, null, cooldown), undefined);
  assert.equal(q.size, 0);
});

test("missing records do not block another chat or trigger unlimited retries", () => {
  let now = 0;
  const q = resumeChats(()=>now);
  q.disconnected([chat("a"), chat("b")], 63);
  const next = ()=>q.next(true, null, new Map([["a", 100]]));
  assert.equal(next(), "b");
  now = 100;
  assert.equal(next(), "a");
  q.failed("a");
  assert.equal(next(), "b");
  q.verified("b");
  now += 4999;
  assert.equal(next(), undefined);
  now++;
  assert.equal(next(), "a");
  q.failed("a");
  now += 14999;
  assert.equal(next(), undefined);
  now++;
  assert.equal(next(), "a");
  q.failed("a");
  assert.equal(q.size, 0);
});

test("an arriving packet prioritizes a known chat but cannot add a claimed sender", () => {
  const q = resumeChats();
  const ids = Array.from({length:63}, (_,i)=>String(i));
  q.disconnected(ids.map(id=>chat(id)), 63);
  assert.equal(q.next(true, null, cooldown, "unknown,62"), "62");
  q.verified("62");
  assert.equal(q.next(true, null, cooldown, "unknown,62"), "0");
  assert.equal(q.size, 62);
});
