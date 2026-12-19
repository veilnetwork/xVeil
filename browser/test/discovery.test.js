import test from "node:test";
import assert from "node:assert/strict";
import { valid, label, query, seedPins, manualRoutes, trustedSeeds } from "../src/discovery.js";
import { endpoint, nodeVerifier, probe } from "../src/tunnel.js";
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
test("a WebSocket echo cannot pass either tunnel check", async t => {
  const server = new WebSocketServer({host:"127.0.0.1", port:0});
  t.after(() => server.close());
  await once(server, "listening");
  server.on("connection", ws => ws.once("message", data => ws.send(data)));
  const url = "ws://127.0.0.1:" + server.address().port + "/ws";
  await assert.rejects(nodeVerifier(""), /VEIL_WSS_NODE_ID/);
  assert.equal(await probe(url), false);
  const verify = await nodeVerifier("1".repeat(64));
  assert.equal(await verify(url), false);
});
test("unconfigured seed check requires a complete binary Veil response", async t => {
  const server = new WebSocketServer({host:"127.0.0.1", port:0});
  t.after(() => server.close());
  await once(server, "listening");
  const url = "ws://127.0.0.1:" + server.address().port + "/ws";
  for (const mode of ["closed","short","invalid","fragmented"]) {
    server.once("connection", ws => ws.once("message", request => {
      if (mode==="closed") return ws.close();
      request[26] ^= 1;
      if (mode==="invalid") request[0] ^= 1;
      ws.send(request.subarray(0,17));
      if (mode==="short") return ws.close();
      ws.send(request.subarray(17));
    }));
    assert.equal(await probe(url), mode==="fragmented",mode);
  }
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
  assert.deepEqual(await query("ws://127.0.0.1:" + relay.address().port, d),
    {events:[fixture],complete:true});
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

test("a late second confirmation cannot publish a reassigned hostname", async t => {
  const dir = mkdtempSync(tmpdir() + "/veil-raced-lease-");
  const file = dir + "/wss";
  const child = Object.assign(new EventEmitter(), {
    stderr: new PassThrough(),
    stdout: new PassThrough(),
    kill() { this.emit("exit"); },
  });
  let checks = 0;
  const pending = Promise.withResolvers();
  const started = Promise.withResolvers();
  const stop = supervise(file, {
    start: () => child,
    initialDelay: 0,
    verify: async () => {
      if (++checks === 1) return true;
      started.resolve();
      return pending.promise;
    },
  });
  t.after(() => {
    stop();
    rmSync(dir, { recursive: true });
  });
  const original = "https://sample-host.trycloudflare.com\n";
  child.stderr.write(original);
  await started.promise;
  child.stderr.write("https://new.trycloudflare.com\n" + original);
  pending.resolve(true);
  // Drain the pending check before the next timer can start.
  await new Promise(resolve => process.nextTick(resolve));
  assert.equal(checks, 2);
  assert.ok(!existsSync(file));
});

test("login discovery requires a node signature bound to this network, time and URL",async()=>{
  const {ed25519}=await import("@noble/curves/ed25519.js");
  const {schnorr}=await import("@noble/curves/secp256k1.js");
  const {blake3}=await import("@noble/hashes/blake3.js");
  const {sha256}=await import("@noble/hashes/sha2.js");
  const hex=b=>Buffer.from(b).toString("hex");
  const seed=new Uint8Array(32).fill(17), account=new Uint8Array(32).fill(19);
  const pk=ed25519.getPublicKey(seed), pin=hex(blake3(pk));
  const now=1700000000, d=fixture.tags[0][1];
  const sign = url => ed25519.sign(Buffer.from(["veil.wss.v1",d,now,url].join("\n")),seed);
  const sig=sign(fixture.content);
  function event(topic=d,time=now,url=fixture.content,sigOverride=sig){
    const author=hex(schnorr.getPublicKey(account));
    const tags=[["d",topic],["expiration",String(time+300)],["veil",hex(pk),hex(sigOverride)]];
    const id=sha256(Buffer.from(JSON.stringify([0,author,time,30078,tags,url])));
    return {pubkey:author,id:hex(id),created_at:time,kind:30078,tags,content:url,sig:hex(schnorr.sign(id,account))};
  }
  assert.ok(valid(event(),d,now,pin));
  const direct = "wss://1.2.3.4/ws";
  assert.ok(valid(event(d,now,direct,sign(direct)),d,now,pin));
  assert.ok(!valid(event(d,now,direct,sign(direct)),d,now));
  assert.ok(!valid(event(d,now,direct),d,now,pin));
  for (const host of ["127.0.0.1","169.254.169.254","10.0.0.1","100.64.1.1",
    "172.20.1.2","192.168.10.1","192.0.2.1","224.0.0.1","127.1","1.2.3.04",
    "1.2.3.4:443","256.0.0.1","1.2.3.4@localhost"]) {
    const url = "wss://"+host+"/ws";
    assert.ok(!valid(event(d,now,url,sign(url)),d,now,pin),host);
  }
  assert.ok(!valid(fixture,d,now,pin));
  assert.ok(!valid(event(),d,now,"0".repeat(64)));
  assert.ok(!valid(event("other"),"other",now,pin));
  assert.ok(!valid(event(d,now+1),d,now,pin));
  assert.ok(!valid(event(d,now,"wss://changed.trycloudflare.com/ws"),d,now,pin));
});

test("a fresh tunnel can outlast ten DNS failures, then loses its lease on a thrown check", async (t) => {
  const dir = mkdtempSync(tmpdir() + "/veil-delayed-lease-");
  const file = dir + "/wss";
  const child = Object.assign(new EventEmitter(), {
    stderr: new PassThrough(),
    stdout: new PassThrough(),
    kill(signal) { this.emit("exit", signal); },
  });
  const observed = [];
  const exited = new Promise(resolve => child.once("exit", resolve));
  const stop = supervise(file, {
    start: () => child,
    verify: async () => {
      observed.push(existsSync(file));
      if (observed.length === 13) throw new Error("resolver");
      return observed.length === 11 || observed.length === 12;
    },
    interval: 5,
    initialDelay: 0,
  });
  t.after(() => {
    stop();
    rmSync(dir, { recursive: true });
  });
  child.stderr.write("https://sample-host.trycloudflare.com\n");
  assert.equal(await exited, "SIGTERM");
  assert.deepEqual(observed, [...Array(12).fill(false), true, ...Array(9).fill(false)]);
  assert.ok(!existsSync(file));
});

test("isolated successes never publish a new or withdrawn tunnel", async (t) => {
  const dir = mkdtempSync(tmpdir() + "/veil-failed-lease-");
  const file = dir + "/wss";
  const child = Object.assign(new EventEmitter(), {
    stderr: new PassThrough(),
    stdout: new PassThrough(),
    kill(signal) {
      this.emit("exit", signal);
    },
  });
  let attempts = 0;
  const leases = [];
  const exited = new Promise((resolve) => child.once("exit",resolve));
  const stop = supervise(file, {
    start: () => child,
    verify: async () => {
      attempts++;
      leases.push(existsSync(file));
      return [1, 3, 4, 6].includes(attempts);
    },
    interval: 8,
    initialDelay: 0,
  });
  t.after(() => {
    stop();
    rmSync(dir, { recursive: true });
  });
  child.stderr.write("https://sample-host.trycloudflare.com\n");
  assert.equal(await exited,"SIGTERM");
  assert.deepEqual(leases, [...Array(4).fill(false), true, ...Array(10).fill(false)]);
  assert.ok(!existsSync(file));
});

import { signedEndpoint } from "./rotation.js";
import { newest, resetSeenFloors } from "../src/discovery.js";
import { blake3 } from "@noble/hashes/blake3.js";

test("the same seed can advertise independently under different rendezvous keys", () => {
  resetSeenFloors();
  const now = Math.floor(Date.now()/1000);
  const first = label("testnet", "one"), second = label("testnet", "two");
  const a = signedEndpoint("first", 1, now, first);
  const b = signedEndpoint("second", 1, now - 60, second);
  assert.deepEqual(newest([a], first), [a]);
  assert.deepEqual(newest([b], second), [b]);
  assert.deepEqual(newest([signedEndpoint("old", 2, now - 30, first)], first), []);
});

test("equal-second tunnel rotation uses the same tie break across queries", () => {
  resetSeenFloors();
  const now = Math.floor(Date.now()/1000);
  const a = signedEndpoint("first", 1, now);
  const b = signedEndpoint("second", 2, now);
  const d = a.tags[0][1];
  const [winner, loser] = a.id < b.id ? [a,b] : [b,a];
  assert.deepEqual(newest([b,a],d), [winner]);
  assert.deepEqual(newest([loser],d), []);
  assert.deepEqual(newest([winner],d), [winner]);
});

test("a connectivity check prioritizes the selected seed before limiting candidates", () => {
  resetSeenFloors();
  const now = Math.floor(Date.now()/1000);
  const selected = signedEndpoint("selected", 1, now - 30);
  const d = selected.tags[0][1];
  const pin = Buffer.from(blake3(Buffer.from(selected.tags[2][1],"hex"))).toString("hex");
  const others = Array.from({length:16}, (_,i)=>signedEndpoint("other"+i, i+2, now, d, i+40));
  assert.deepEqual(newest([...others,selected],d,"",pin)[0], selected);
  assert.deepEqual(newest(others,d,pin), []);
});
test("rotating Nostr authors cannot reintroduce a superseded Veil address", () => {
  // Each assertion is its own scenario: the cross-query floor deliberately remembers
  // what was seen, so a case that means to start fresh must say so.
  resetSeenFloors();
  const now = Math.floor(Date.now()/1000);
  const old = signedEndpoint("original", 1, now - 60);
  const rotated = signedEndpoint("replacement", 2, now);
  const replay = signedEndpoint("original", 3, now - 60);
  const d = old.tags[0][1];
  assert.deepEqual(newest([old, rotated, replay], d), [rotated]);
  resetSeenFloors();
  assert.deepEqual(newest([rotated, old, replay], d), [rotated]);
  resetSeenFloors();
  assert.deepEqual(newest([old, {...rotated,content:old.content}], d), [old]);
});

test("a replay in a LATER query is refused even with the cache gone", () => {
  resetSeenFloors();
  const now = Math.floor(Date.now()/1000);
  const fresh = signedEndpoint("replacement", 2, now);
  const stale = signedEndpoint("original", 1, now - 60);
  const d = fresh.tags[0][1];
  // First query sees the newer record.
  assert.deepEqual(newest([fresh], d), [fresh]);
  // A later query offering only the older one must not resurrect it: the floor
  // survives the batch, which is what the caller's cache could not guarantee.
  assert.deepEqual(newest([stale], d), []);
  // A genuinely newer record still gets through.
  const newer = signedEndpoint("third", 4, now + 1);
  assert.deepEqual(newest([newer], d), [newer]);
  resetSeenFloors();
});

test("the selected node can follow a full page of unrelated relay events", async t => {
  const d = label("testnet", "crowded");
  const now = Math.floor(Date.now()/1000);
  const target = signedEndpoint("chosen", 1, now-1, d);
  const pin = Buffer.from(blake3(Buffer.from(target.tags[2][1],"hex"))).toString("hex");
  const backup = signedEndpoint("backup", 27, now-2, d, 102);
  const backupPin = Buffer.from(blake3(Buffer.from(backup.tags[2][1],"hex"))).toString("hex");
  const others = Array.from({length:20}, (_,i)=>signedEndpoint("other"+i,i+2,now,d,i+50));
  const relay = new WebSocketServer({port:0,host:"127.0.0.1"});
  t.after(()=>relay.close());
  await once(relay,"listening");
  let filter;
  relay.on("connection",ws=>ws.on("message",data=>{
    const [,id,request] = JSON.parse(data);
    filter = request;
    for (const e of [...others,target,backup].slice(0,request.limit)) {
      ws.send(JSON.stringify(["EVENT",id,e]));
    }
    ws.send(JSON.stringify(["EOSE",id]));
  }));
  const {events} = await query("ws://127.0.0.1:"+relay.address().port,d,2000,undefined,pin);
  assert.deepEqual(newest(events,d,pin),[target]);
  const pins=[pin,backupPin];
  const multi=await query("ws://127.0.0.1:"+relay.address().port,d,2000,undefined,pins);
  assert.deepEqual(trustedSeeds(multi.events,d,pins).map(c=>c.event),[target,backup]);
  assert.deepEqual(filter,{kinds:[30078],"#d":[d],limit:64});
});

test("only the requested subscription can confirm empty discovery", async t => {
  const relay = new WebSocketServer({port:0,host:"127.0.0.1"});
  t.after(()=>relay.close());
  await once(relay,"listening");
  const url = "ws://127.0.0.1:"+relay.address().port;
  for (const mode of ["close","refuse","partial","empty"]) {
    relay.once("connection",ws=>ws.on("message",data=>{
      const [,id] = JSON.parse(data);
      ws.send(JSON.stringify(["EOSE","another"]));
      ws.send(JSON.stringify(["AUTH","challenge"]));
      if (mode==="partial") ws.send(JSON.stringify(["EVENT",id,fixture]));
      if (mode==="refuse") ws.send(JSON.stringify(["CLOSED",id,"restricted"]));
      if (mode==="empty") ws.send(JSON.stringify(["EOSE",id]));
      ws.close();
    }));
    assert.deepEqual(await query(url,fixture.tags[0][1]), {
      complete:mode==="empty",
      events:mode==="partial" ? [fixture] : [],
    },mode);
  }
  assert.deepEqual(await query(url,"unused",100,AbortSignal.abort()),{complete:false,events:[]});
});

test("trusted seeds keep independent rotation floors, priorities and pins", () => {
  const d=label("testnet","backups"), now=Math.floor(Date.now()/1000);
  const a=signedEndpoint("old",1,now-30,d,45);
  const b=signedEndpoint("second",2,now-60,d,46);
  const other=signedEndpoint("unlisted",3,now,d,47);
  const c=signedEndpoint("new",4,now-2,d,45);
  const pin=e=>Buffer.from(blake3(Buffer.from(e.tags[2][1],"hex"))).toString("hex");
  const pins=seedPins(pin(a).toUpperCase()+"\n"+pin(b)+" "+pin(a));
  assert.deepEqual(pins,[pin(a),pin(b)]);
  assert.equal(seedPins(pins.join(" "),true),null);
  assert.equal(seedPins(pin(a)+" bad"),null);
  assert.equal(seedPins(Array(5).fill(pin(a)).join(" ")),null);
  assert.deepEqual(trustedSeeds([b,a,other,{...c,content:other.content}],d,pins),
    [{pin:pin(a),event:a},{pin:pin(b),event:b}]);
  const dropped = {pin:pin(a),url:a.content};
  const all = [...pins,pin(other)];
  const order = route => trustedSeeds([a,b,other],d,all,route).map(c=>c.pin);
  assert.deepEqual(order(dropped), [pin(b),pin(other),pin(a)]);
  assert.deepEqual(order({pin:pin(b),url:b.content}), [pin(other),pin(a),pin(b)]);
  assert.deepEqual(order({pin:pin(other),url:other.content}), all);
  assert.deepEqual(order({pin:pin(a),url:b.content}), all);
  assert.deepEqual(trustedSeeds([a],d,pins,dropped),[{pin:pin(a),event:a}]);
  assert.deepEqual(trustedSeeds([c,b,a],d,pins,dropped).map(c=>c.pin),pins);
  assert.deepEqual(trustedSeeds([c,b,a],d,pins),[{pin:pin(a),event:c},{pin:pin(b),event:b}]);
  assert.deepEqual(trustedSeeds([a,b],d,pins),[{pin:pin(b),event:b}]);
});

test("failed WSS upgrade reports only the Cloudflare error code, with bounded reads", async (t) => {
  const { createServer } = await import("node:http");
  const server = createServer();
  const warnings = [];
  t.mock.method(console, "warn", (...args) => warnings.push(args.join(" ")));
  let reply;
  server.on("upgrade", (_, socket) => {
    socket.on("error", () => socket.destroy());
    socket.write(
      "HTTP/1.1 " +
        reply.status +
        " Error\r\nConnection: close\r\nContent-Type: text/plain\r\n\r\n",
    );
    socket.write(reply.body.slice(0, 8));
    if (reply.stall) socket.write(reply.body.slice(8));
    else socket.end(reply.body.slice(8));
  });
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  t.after(() => server.close());
  for (reply of [
    {
      status: 530,
      body: "error code: 1033\nprivate",
      expected: "530 (Cloudflare 1033)",
    },
    {
      status: 530,
      body: '<span data-translate="error">Error</span> <span>1016</span> private',
      expected: "530 (Cloudflare 1016)",
    },
    { status: 530, body: "private 1033", expected: "530" },
    {
      status: 530,
      body: "x".repeat(20000) + "error code: 1033",
      stall: true,
      expected: "530",
    },
    { status: 530, body: "private", stall: true, expected: "530" },
    { status: 502, body: "error code: 1033", expected: "502" },
  ]) {
    assert.equal(
      await probe("ws://127.0.0.1:" + server.address().port + "/ws"),
      false,
    );
    assert.deepEqual(warnings.splice(0), [
      "Tunnel probe failed " + reply.expected,
    ]);
  }
});

test("manual WSS failover preserves explicit ID positions and rejects the whole invalid list",()=>{
  const a="a".repeat(64), b="b".repeat(64);
  const x="wss://first.example/ws", y="wss://second.example:8443/ws", z="wss://[::1]/ws";
  const list=[x,y,z].join("\r\n");
  assert.deepEqual(manualRoutes(list,a).routes,[x,y,z].map(url=>({url,pin:a})));
  assert.deepEqual(manualRoutes(list,[a,a,b].join("\n"),{url:y,pin:a}).routes,
    [{url:z,pin:b},{url:x,pin:a},{url:y,pin:a}]);
  assert.deepEqual(manualRoutes(x,"").routes,[{url:x,pin:""}]);
  for(const ids of ["",a+" "+b,a+" wrong "+b,[a,a,b,b].join("\n")])
    assert.equal(manualRoutes(list,ids).error,"badpin");
  for(const extra of ["wss://first.example:443/ws","wss://user@other.example/ws","ws://host/ws",
    "wss://test/a/../ws",x+"?",x+"#",x+"?token=x",x+" "+y,"",list+"\n"+y])
    assert.equal(manualRoutes(x+"\n"+extra,a).error,"invalid");
});

test("cold discovery revalidates the signed route, pin, network and expiry independently of the worker",async t=>{
  const {savedSeeds} = await import("../src/discovery.js");
  let stored;
  // Only model the slot here. Chrome covers real transactions and the
  // encrypted round trip through a new worker on the native stand.
  const session = {
    signal:new AbortController().signal,
    credential:{
      seal_routes: text=>new TextEncoder().encode(text),
      open_routes: bytes=>new TextDecoder().decode(bytes),
    },
    db:{transaction(){
      const req={result:stored};
      const tx={
        objectStore:()=>({get:()=>req,put:value=>stored=value,delete:()=>stored=undefined}),
        abort:()=>tx.onabort(),
      };
      queueMicrotask(()=>{ req.onsuccess(); tx.oncomplete(); });
      return tx;
    }},
  };
  const time=1700000000;
  let now=time;
  t.mock.method(Date,"now",()=>now*1000);
  t.after(resetSeenFloors);
  const d=label("testnet","ключ"), other=label("testnet","другой");
  const latest=signedEndpoint("current",12,time,d);
  const earlier=signedEndpoint("before",11,time-15,d);
  const id=Buffer.from(blake3(Buffer.from(latest.tags[2][1],"hex"))).toString("hex");
  const cold=(events=[],network=d,pins=[id])=>{
    resetSeenFloors();
    return savedSeeds(session,network,pins,events);
  };
  await cold([{...latest,untrusted:"relay metadata"}]);
  assert.deepEqual(JSON.parse(session.credential.open_routes(stored)),[latest]);
  assert.deepEqual(await cold([],other),[]);
  assert.deepEqual(await cold([],d,["b".repeat(64)]),[]);
  assert.deepEqual(await cold([earlier]),[latest]);
  const original=stored;
  stored=session.credential.seal_routes(JSON.stringify([{...latest,content:earlier.content}]));
  assert.deepEqual(await cold(),[]);
  stored=original;
  now+=299;
  assert.deepEqual(await cold(),[latest]);
  now++;
  assert.deepEqual(await cold(),[]);
  assert.equal(stored,undefined);
  session.db.transaction=()=>{throw Error("storage unavailable");};
  const fresh=signedEndpoint("new",13,now,d);
  assert.deepEqual(await cold([fresh]),[fresh]);
});

test("fixed IP lease requires two pinned WSS successes and withdraws immediately on failure", async t => {
  const {renewEndpoint} = await import("../src/direct-seed.js");
  const dir = mkdtempSync(tmpdir() + "/direct-seed-");
  t.after(() => rmSync(dir, {recursive:true,force:true}));
  const file = dir + "/endpoint";
  const pin = "f".repeat(64);
  let attempts = 0;
  const verifier = async key => {
    assert.equal(key,pin);
    return async url => {
      assert.equal(url,"wss://1.2.3.4/ws");
      return ++attempts !== 4;
    };
  };
  await renewEndpoint(file,"1.2.3.4",pin,verifier);
  assert.equal(attempts,2);
  assert.equal(readFileSync(file,"utf8"),"wss://1.2.3.4/ws");
  await assert.rejects(renewEndpoint(file,"1.2.3.4",pin,verifier));
  assert.equal(existsSync(file),false);
  await assert.rejects(renewEndpoint(file,"1.2.3.4@localhost",pin,verifier));
  assert.equal(attempts,4);
});
