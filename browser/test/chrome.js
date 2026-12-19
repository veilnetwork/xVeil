import { scanNativeReply } from "./camera-fixture.js";
import { testMedia } from "./media.js";
import { nativeMedia } from "./native-rtc.js";
import { testCalls } from "./rtc.js";
import { blake3 } from "@noble/hashes/blake3.js";
import { signedEndpoint } from "./rotation.js";
import { existsSync } from "node:fs";
import { createHash } from "node:crypto";
import { chromium } from "playwright-core";
import { createServer } from "node:https";
import { createServer as local } from "node:http";
import { writeFileSync, readFileSync, mkdtempSync, rmSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { tmpdir } from "node:os";
import { once } from "node:events";
import fixture from "./fixture.json" with { type: "json" };
import assert from "node:assert/strict";
import WebSocket, { WebSocketServer } from "ws";

// Lose the acceptance after decryption. Keep both ratchets and the
// transport counters intact, and compare the retry with the initial request.
async function dropFirstAcceptance(worker) {
  await worker.evaluate(async()=>{
    const {Probe}=await import("./protocol/veil.js");
    const send=Probe.prototype.send_direct, read=Probe.prototype.take_direct;
    const decoder=new TextDecoder();
    let first, lost=false;
    Probe.prototype.send_direct=function(peer,bytes,now) {
      const text=decoder.decode(bytes);
      if (JSON.parse(text).t===0) {
        if (!first) first={peer,text,cr:JSON.parse(text).cr};
        else if (lost) {
          globalThis.sameRequest=peer===first.peer && text===first.text;
          Probe.prototype.send_direct=send;
        }
      }
      return send.call(this,peer,bytes,now);
    };
    Probe.prototype.take_direct=function(now) {
      let data=read.call(this,now);
      while (data && first && !globalThis.sameRequest) {
        const frame=JSON.parse(decoder.decode(data));
        if (frame.t!==1 || frame.cr!==first.cr) break;
        lost=true;
        data=read.call(this,now);
      }
      if (globalThis.sameRequest) Probe.prototype.take_direct=read;
      return data;
    };
  });
}

const firstSeed = process.env.VEIL_CLI_TEST && process.env.VEIL_ROTATION
  ? signedEndpoint("silent", 72, Math.floor(Date.now()/1000),
      JSON.parse(process.env.VEIL_ROTATION)[0].tags[0][1], 97) : null;
const firstPin = firstSeed &&
  Buffer.from(blake3(Buffer.from(firstSeed.tags[2][1],"hex"))).toString("hex");
const backupSeed = firstSeed && JSON.parse(process.env.VEIL_ROTATION)[2];
const backupPin = backupSeed &&
  Buffer.from(blake3(Buffer.from(backupSeed.tags[2][1],"hex"))).toString("hex");
const dir = mkdtempSync(tmpdir() + "/veil-test-");
const browser = await chromium.launch({ channel: "chrome", headless: true, args:(process.env.VEIL_CLI_TEST || process.env.PAIR_TARGET) ? ["--use-fake-device-for-media-stream","--use-fake-ui-for-media-stream","--mute-audio"] : [] });
let server, site;
try {
  execFileSync(
    "openssl",
    [
      "req",
      "-x509",
      "-newkey",
      "rsa:2048",
      "-nodes",
      "-days",
      "1",
      "-subj",
      "/CN=localhost",
      "-keyout",
      dir + "/key",
      "-out",
      dir + "/cert",
    ],
    { stdio: "ignore" },
  );
  server = createServer({
    key: readFileSync(dir + "/key"),
    cert: readFileSync(dir + "/cert"),
  });
  site = local((req, res) => {
    const path = new URL(req.url, "https://localhost").pathname;
    const type = {
      wasm: "application/wasm",
      mjs: "application/javascript",
      js: "application/javascript",
      html: "text/html",
      css: "text/css",
    }[path.split(".").pop()];
    function asset(path) {
      let file = readFileSync(path === "/journal-test.js" ? "src/journal.js" : "build/web" + path);
      if (path === "/protocol/veil.js" && process.env.PAIR_TARGET && process.env.XVEIL_TEST_FILE_LOSS) {
        // Discard one part before encryption and one receipt after decryption.
        // Leave the transport sequence and the production client untouched.
        file += `
          // Interrupt the first linked lookup per worker at the socket boundary.
          const check=Probe.prototype.check_link, send=WebSocket.prototype.send;
          let lookup;
          Probe.prototype.check_link=function(){
            Probe.prototype.check_link=check;
            return lookup=check.call(this);
          };
          WebSocket.prototype.send=function(data){
            if(lookup && data===lookup){
              WebSocket.prototype.send=send;
              throw new DOMException("Test socket interrupted","InvalidStateError");
            }
            return send.call(this,data);
          };
          const sendSibling=Probe.prototype.send_sibling;
          Probe.prototype.send_sibling=function(target,data,now){
            if(globalThis.dropPull && decodeFrame(data).t===26){
              globalThis.dropPull=false;
              return [];
            }
            return sendSibling.call(this,target,data,now);
          };
          const sendFrame=Probe.prototype.send_direct, readFrame=Probe.prototype.take_direct;
          let lostPart=false, lostReceipt=false, tid, directId, repeated=false;
          const decodeFrame=data=>JSON.parse(new TextDecoder().decode(data));
          Probe.prototype.send_direct=function(target,data,now){
            const frame=decodeFrame(data);
            if(frame.t===2 && frame.b==="Hello from Chrome"){
              if (!directId) directId=frame.i;
              else if (frame.i===directId) {
                repeated=true;
                console.log("QA repeated text");
              }
            }
            if(frame.t===3 && !tid) tid=JSON.parse(frame.b).tid;
            if(frame.t===4 && !lostPart && JSON.parse(frame.b).tid===tid && JSON.parse(frame.b).i===2){
              lostPart=true;
              console.log("QA dropped file part");
              return [];
            }
            return sendFrame.call(this,target,data,now);
          };
          const pending=[], injected=new Set();
          Probe.prototype.take_direct=function(now){
            if(pending.length) return pending.shift();
            let data=readFrame.call(this,now);
            // Simulate two interrupted transfers before a genuine update.
            // Only inject partial copies locally after decryption.
            if(data){
              const frame=decodeFrame(data);
              if((frame.t===25 || frame.t===29) && !injected.has(frame.t)){
                const part=JSON.parse(frame.b);
                injected.add(frame.t);
                for(const digit of ["1","2"]){
                  const fields=part.tid.split(":");
                  fields[2]=digit.repeat(64);
                  const tid=fields.join(":");
                  pending.push(new TextEncoder().encode(JSON.stringify({
                    ...frame,fid:frame.fid.replace(part.tid,tid),b:JSON.stringify({...part,tid})
                  })));
                }
                pending.push(data);
                console.log("QA stalled transfers "+frame.t);
                return pending.shift();
              }
            }
            while(data && directId && !repeated){
              const frame=decodeFrame(data);
              if(frame.t!==5 || frame.i!==directId) break;
              console.log("QA dropped text receipt");
              data=readFrame.call(this,now);
            }
            if(data && tid && !lostReceipt){
              const frame=decodeFrame(data);
              if(frame.t===5 && frame.i===tid){
                lostReceipt=true;
                console.log("QA dropped file receipt");
                data=readFrame.call(this,now);
              }
            }
            return data;
          };
        `;
      }
      if (path === "/profile-worker.js" && (process.env.VEIL_ROTATION || process.env.VEIL_ADVERT)) {
        const records = process.env.VEIL_ROTATION ? JSON.parse(process.env.VEIL_ROTATION)
          : [JSON.parse(process.env.VEIL_ADVERT)];
        // Only intercept discovery in the login worker. Both addresses
        // reach the same live peer, so a stale cache would appear to work.
        file = `
          const realSocket = self.WebSocket;
          const firstSeed = ${JSON.stringify(firstSeed)};
          const [oldSeed,newSeed,backup] = ${JSON.stringify(records)};
          let single = false, manualOnly = false, cold = false;
          if (backup) self.addEventListener("message", ({data})=>{
            if (data?.login) single = !data.login.address && !data.login.pin.includes("\\n");
          });
          self.addEventListener("message", ({data})=>{
            if (data?.qaOfflineRelays) {
              cold = true;
              single = false;
            }
            if (!data?.login?.address) return;
            manualOnly = !data.login.fallback;
            if (!manualOnly) queries = 1;
          });
          // Exercise two transient failures before the stock client's cold login.
          let queries = ${process.env.VEIL_CLI_TEST ? -2 : 0};
          self.WebSocket = class extends realSocket {
            constructor(url) {
              if (url.startsWith("wss://timeout-")) return new realSocket("wss://${host}/ws","manual-stall");
              if (url === "wss://manual-a.example/ws" || url === "wss://manual-b.example/ws")
                return new realSocket("wss://${host}/ws",url.includes("manual-a")?"manual-a":"manual-b");
              if (single && url === oldSeed.content) return new realSocket("wss://${host}/ws","stale");
              if (single && url === newSeed.content) return new realSocket("wss://${host}/ws","replacement");
              if (firstSeed && url === firstSeed.content) return new realSocket("wss://${host}/ws","silent");
              if (backup && url === backup.content) return new realSocket("wss://${host}/ws","backup");
              if (backup && url === "wss://127.0.0.1:18089/ws")
                return new realSocket("wss://${host}/ws","recipient");
              if (!newSeed && url === oldSeed.content) return new realSocket("wss://${host}/ws");
              if (url === oldSeed.content || url === newSeed?.content)
                return new realSocket("wss://${host}/ws", url===oldSeed.content ? "old" : "new");
              if (url === "wss://${host}/ws") return new realSocket(url);
              if (manualOnly) return new realSocket("wss://${host}/ws","unexpected-discovery");
              if (cold) throw Error("offline relays");
              const primary = url === "wss://nos.lol";
              if (!primary && !(newSeed && url === "wss://offchain.pub")) throw Error("offline");
              return new class {
                constructor(){ setTimeout(()=>this.onopen?.(),0); }
                send(data){
                  const [,id]=JSON.parse(data);
                  // Cold login needs a fallback. On reconnect the primary only
                  // knows the old address, even after the backup sees rotation.
                  if (primary) queries++;
                  if (!single && queries < 0) return this.onclose?.();
                  // Only the first fallback request sees the replacement.
                  // Recovery after its early close must use the signed cache.
                  const entries = single ? [!primary && queries===-1 ? newSeed : oldSeed]
                    : queries===0 || (primary && newSeed && queries===1) ? []
                    : !primary && queries===2 ? [newSeed] : [oldSeed];
                  if (firstSeed && entries.length) entries.push(firstSeed);
                  if (backup && queries >= 4) entries.push(backup);
                  for (const e of entries) this.onmessage({data:JSON.stringify(["EVENT",id,e])});
                  this.onmessage({data:JSON.stringify(["EOSE",id])});
                }
                close(){}
              }();
            }
          };
        `+file;
      }
      return file;
    }
    try {
      let file = asset(path);
      if (path === "/sw.js") {
        // Only this loopback origin injects signed seed fixtures and loss
        // simulation. Pin those exact test bytes in its worker as well.
        file = file.toString().replace(/^const integrity = (.+);$/m, (_, json) => {
          const hashes = JSON.parse(json);
          for (const name of ["profile-worker.js","protocol/veil.js"]) {
            hashes[name] = "sha256-" + createHash("sha256").update(asset("/"+name)).digest("base64");
          }
          return "const integrity = " + JSON.stringify(hashes) + ";";
        });
      }
      res
        .writeHead(200, { "Content-Type": type || "application/octet-stream" })
        .end(file);
    } catch {
      res.writeHead(404).end();
    }
  });
  const wss = new WebSocketServer({
    server, path: "/ws",
    verifyClient: (_, done) => tunnelFault === "upgrade" ? done(false, 530, "Tunnel unavailable") : done(true),
  });
  let received = false;
  let attempt = 0;
  let replies = 0;
  let proof, peerProof;
  let replayedPeer=false;
  const confirmations=[];
  let replayed=false;
  const identities=[];
  const negative = process.env.VEIL_NEGATIVE_TEST;
  const corrupted = [];
  const seedAttempts=[];
  let echoManualReconnect = false;
  let tunnelFault;
  let droppedFrames = 0;
  let mutedSocket, suppressed=0;
  if (process.env.VEIL_NATIVE_TEST) {
    wss.on("connection", (ws) => {
      if (ws.protocol && ws.protocol !== "recipient") seedAttempts.push(ws.protocol);
      if (ws.protocol==="replacement" && seedAttempts.indexOf("replacement")===seedAttempts.length-1)
        return ws.close();
      if (ws.protocol==="stale" || (!ws.protocol && echoManualReconnect)) {
        if (!ws.protocol) echoManualReconnect = false;
        ws.once("message", data=>ws.send(data));
        return;
      }
      if (ws.protocol==="manual-stall") return;
      if (ws.protocol==="silent") {
        // First stall, then echo an invalid response, then close outright.
        // Every attempt must fall through to the other pinned identity.
        if (seedAttempts.length===3) ws.on("message", data=>ws.send(data));
        else if (seedAttempts.length>1) ws.close();
        return;
      }
      const partial=tunnelFault==="partial";
      if (tunnelFault && !partial) {
        const mode = tunnelFault;
        ws.on("message", data => {
          droppedFrames++;
          if (mode === "echo") ws.send(data);
        });
        return;
      }
      const upstream = new WebSocket(["backup","recipient"].includes(ws.protocol)
        ? "ws://127.0.0.1:18089/ws" : "ws://127.0.0.1:18088/ws");
      upstream.on("error", () => ws.close());
      ws.on("message", (data) => {
        received = true;
        if (auth && data[5]===0 && data.readUInt16BE(6)===4) confirmations.push(index);
        if (auth && data.readUInt16BE(6) === 0)
          identities.push(data.subarray(26,58).toString("hex"));
        if (auth && data.readUInt16BE(6) === 15) {
          if (index === 9) proof = Buffer.from(data);
          if (index === 10) {
            assert.ok(proof);
            assert.notDeepEqual(data, proof);
            data = proof;
            replayed = true;
          }
        }
        if (upstream.readyState === WebSocket.OPEN) upstream.send(data);
        else upstream.once("open", () => upstream.send(data));
      });
      const corruptFrame = negative ? [-1, 3, 6, -1][attempt++] : -1;
      const index=attempt;
      const persistent = attempt > 6;
      const auth = attempt > 8;
      let frame = 0;
      let pending = Buffer.alloc(0);
      upstream.on("message", (data) => {
        if(ws===mutedSocket) { suppressed++; return; }
        pending = Buffer.concat([pending, data]);
        while (pending.length >= 24) {
          const end = 24 + pending.readUInt32BE(12);
          if (pending.length < end) break;
          let packet = pending.subarray(0, end);
          if(auth && packet[5]===0 && packet.readUInt16BE(6)===15) {
            if(index===9) peerProof=Buffer.from(packet);
            if(index===11) {
              assert.ok(peerProof);
              assert.notDeepEqual(peerProof,packet);
              packet=peerProof;
              replayedPeer=true;
            }
          }
          pending = pending.subarray(end);
          if (frame === corruptFrame) {
            corrupted.push(frame);
            // Change the KA signature or the AEAD tag.
            packet[frame === 3 ? 24 + 48 : end - 1] ^= 1;
          }
          if (persistent && frame === 8) replies++;
          frame++;
          if (partial && frame>1) { suppressed++; continue; }
          ws.send(packet.subarray(0, 11));
          ws.send(packet.subarray(11));
        }
      });
      upstream.on("close", () => ws.close());
      ws.on("close", () => upstream.close());
    });
  } else
    wss.on("connection", (ws) =>
      ws.on("message", (buf) => {
        assert.equal(buf.toString("ascii", 0, 4), "OVL1");
        assert.equal(buf.readUInt32BE(12) + 24, buf.length);
        assert.equal(buf.readUInt16BE(24), 2);
        received = true;
        const reply = Buffer.from(buf);
        reply.fill(5, 26, 58);
        ws.send(reply.subarray(0, 11));
        ws.send(reply.subarray(11));
      }),
    );
  server.listen(0, "127.0.0.1");
  await once(server, "listening");
  const page = await browser.newPage({ ignoreHTTPSErrors: true });
  const errors = [];
  page.on("pageerror", (e) => errors.push(String(e)));
  const host = "127.0.0.1:" + server.address().port;
  site.listen(0, "127.0.0.1");
  await once(site, "listening");
  const losses=new Set();
  page.on("console",msg=>{if(msg.text().startsWith("QA dropped file ")) losses.add(msg.text());});
  const stalled=new Set();
  page.on("console",msg=>{
    if(msg.text().startsWith("QA stalled transfers ")) stalled.add(msg.text());
  });
  const textLosses=new Set();
  page.on("console",msg=>{
    if (["QA dropped text receipt","QA repeated text"].includes(msg.text())) textLosses.add(msg.text());
  });
  await page.goto("http://127.0.0.1:" + site.address().port + "/index.html");
  await page.waitForSelector("flutter-view", {
    state: "attached",
    timeout: 15000,
  });
  if (!process.env.VEIL_NATIVE_TEST) {
    await page.evaluate(async () => {
      const {acceptLinkIssue,checkRecipientsAgainstVault} = await import("/journal-test.js");
      const proto = await import("./protocol/veil.js");
      await proto.default();
      const open = () => new Promise((resolve,reject)=>{
        const req = indexedDB.open("withdrawal-test");
        req.onupgradeneeded = ()=>req.result.createObjectStore("vault");
        req.onsuccess = ()=>resolve(req.result);
        req.onerror = reject;
      });
      const pass = "recipient-test";
      const record = proto.create_profile(pass);
      const delegate = (bytes,epoch)=>{
        const profile = proto.unlock_profile(pass, bytes);
        try { return profile.delegate_at_epoch(1800000000n,epoch); }
        finally { profile.free(); }
      };
      const peer = "aa".repeat(32), other = "bb".repeat(32);
      const active = "12".repeat(32), withdrawn = "34".repeat(32);
      const old = peer+":"+active+","+withdrawn+":";
      const current = peer+":"+active+":"+withdrawn;
      const first = delegate(record,0n);
      const db = await open(), tab = await open();
      const [newer,older] = await Promise.all([
        acceptLinkIssue(db,first,30n),acceptLinkIssue(tab,first,29n)
      ]);
      if (!newer || older) throw Error("concurrent link rollback");
      const check = checkRecipientsAgainstVault;
      const [saved, blocked] = await Promise.all([
        check(db,first,current), check(tab,first,old)
      ]);
      if (saved.size || !blocked.has(peer)) throw Error("concurrent withdrawal");
      db.close(); tab.close(); first.free();
      const reopened = await open();
      const rotated = delegate(record,1n), separate = delegate(proto.create_profile(pass),0n);
      if (!(await check(reopened,rotated,old)).has(peer) ||
          (await check(reopened,rotated,current)).size ||
          (await check(reopened,rotated,other+":"+withdrawn+":")).size ||
          (await check(reopened,separate,old)).size)
        throw Error("withdrawal scope");
      if (await acceptLinkIssue(reopened,rotated,29n) ||
          !await acceptLinkIssue(reopened,rotated,30n) ||
          !await acceptLinkIssue(reopened,rotated,31n))
        throw Error("link issue after reopen");
      const tx = reopened.transaction("vault","readwrite");
      tx.objectStore("vault").put(new Uint8Array(72),"link-issue.v1");
      let refused = false;
      try { await acceptLinkIssue(reopened,rotated,32n); } catch { refused=true; }
      if (!refused) throw Error("corrupted link issue");
      reopened.close(); rotated.free(); separate.free();
    });
    console.log("Recipient withdrawal survived concurrent tabs, vault reopen and rotation, scoped to one profile and peer");
  }
  // Two independent connections reading the same checkpoint can only
  // advance the chain once, even if both submit before the first commit.
  const writers = await page.evaluate(async () => {
    const {journal,commitAll} = await import("/journal-test.js");
    const open = () => new Promise((resolve,reject)=>{
      const req = indexedDB.open("journal-conflict");
      req.onupgradeneeded = ()=>req.result.createObjectStore("vault");
      req.onsuccess = ()=>resolve(req.result);
      req.onerror = reject;
    });
    const handles = await Promise.all([open(),open()]);
    const fake = {
      use_archive_anchor:()=>{}, legacy_devices:()=>"",
      history_slot:()=>"pair", seal_peer:()=>new Uint8Array(72),
      checkpoint:s=>new TextEncoder().encode(s),
      resume_history:b=>new TextDecoder().decode(b),
    };
    const results=[];
    for (const n of [0,2]) {
      const pair = await Promise.all(handles.map(db=>journal(db,fake,()=>0,fake,"peer")));
      const attempts=await Promise.allSettled(pair.map((j,i)=>j.commit(String(n+i))));
      results.push(attempts.map(a=>a.status).sort());
    }
    const independent={...fake,history_slot:()=>"other",file_record:(_,bytes)=>bytes};
    const original=await journal(handles[1],independent,()=>0,fake,"other");
    original.stageFile("old",new Uint8Array([17]));
    await original.commit("{}");
    const other=await journal(handles[0],independent,()=>0,fake,"other");
    const stale=await journal(handles[0],fake,()=>0,fake,"peer");
    const winner=await journal(handles[1],fake,()=>0,fake,"peer");
    other.stageFile("old",null);
    other.stageFile("new",new Uint8Array([21]));
    await winner.commit("88");
    const conflict=await Promise.allSettled([commitAll(handles[0],[other.prepare("77"),stale.prepare("55")])]);
    if(conflict[0].status!=="rejected") throw Error("expected multi-writer conflict");
    const recovered=await journal(handles[0],independent,()=>0,fake,"other");
    if(Object.keys(recovered.saved).length || typeof recovered.saved!=="object") throw Error("partial group commit");
    if((await recovered.readFile("old"))?.[0]!==17 || await recovered.readFile("new"))
      throw Error("archive parts changed on transaction abort");
    await commitAll(handles[1],[other.prepare("77"),winner.prepare("66")]);
    if(await recovered.readFile("old") || (await recovered.readFile("new"))?.[0]!==21)
      throw Error("archive parts did not switch atomically");
    if((await journal(handles[0],independent,()=>0,fake,"other")).saved!==77 ||
       (await journal(handles[0],fake,()=>0,fake,"peer")).saved!==66) throw Error("incomplete group commit");
    const first="1".repeat(64), second="2".repeat(64);
    let anchor, devices=[second,first];
    const moved={...fake,
      legacy_devices:()=>devices.join(","),
      history_slot:()=>anchor,
      use_archive_anchor:id=>{anchor=id;},
      open_peer:b=>new TextDecoder().decode(b),
      seal_peer:id=>new TextEncoder().encode(id),
    };
    const db=handles[0];
    db.transaction("vault","readwrite").objectStore("vault").put(fake.checkpoint("42"),"chat."+first);
    for(const list of [[second,first],[second]]) {
      devices=list;
      const j=await journal(db,moved,()=>0,moved,"peer");
      if(j.saved!==42 || anchor!==first) throw Error("lost legacy archive");
    }
    handles.forEach(db=>db.close());
    return results;
  });
  assert.deepEqual(writers,[["fulfilled","rejected"],["fulfilled","rejected"]]);
  const pin = process.env.VEIL_NATIVE_TEST ? process.env.VEIL_TEST_PIN : "";
  if (process.env.VEIL_NATIVE_TEST) assert.match(pin, /^[a-f0-9]{64}$/);
  const probe = (id) => page.evaluate(
    ([host, id]) => globalThis.checkVeil("testnet", "", "wss://" + host + "/ws", id),
    [host, id],
  );
  if (process.env.VEIL_CLI_TEST && !negative && pin) {
    // A real tunnel may upgrade successfully and still drop all frames.
    tunnelFault = "upgrade";
    assert.equal(await probe(pin), "offline");
    tunnelFault = "echo";
    assert.equal(await probe(""), "unverified");
    tunnelFault = "silent";
    assert.equal(await probe(pin), "silent");
    assert.equal(droppedFrames, 2);
    tunnelFault = "partial";
    assert.equal(await probe(pin), "interrupted");
    assert.ok(suppressed>0);
    tunnelFault = undefined;
    console.log("Distinguished HTTP 530, echo, silent and interrupted WSS before retrying the native node");
    if (backupPin) {
      const pair=await page.evaluate(([host,pin,backup])=>globalThis.checkVeil("testnet","",
        "wss://"+host.replace("127.0.0.1","localhost")+"/ws\nwss://"+host+"/ws",backup+"\n"+pin),[host,pin,backupPin]);
      assert.equal(pair,"verified");
    }
  }
  if (negative) {
    assert.equal(await probe("0".repeat(64)), "unverified");
    assert.equal(await probe(pin), "unverified");
    assert.equal(await probe(pin), "unverified");
    assert.deepEqual(corrupted, [3, 6]);
  }
  assert.equal(await probe(pin), pin ? "verified" : host);
  assert.ok(received);
  assert.ok(
    await page.evaluate(() =>
      performance
        .getEntriesByType("resource")
        .some((r) => r.name.endsWith("main.dart.wasm")),
    ),
  );
  await page.evaluate(() =>
    Promise.race([
      navigator.serviceWorker.ready.then(() => true),
      new Promise((_, reject) =>
        setTimeout(() => reject(Error("cache not ready")), 15000),
      ),
    ]),
  );
  let queries = 0, adverts = [fixture], backup = [];
  await page.routeWebSocket(
    /^wss:\/\/(relay\.damus\.io|nos\.lol|relay\.primal\.net|nostr\.mom|nostr\.oxtr\.dev|offchain\.pub|relay\.snort\.social)\//,
    (socket) => {
      socket.onMessage((message) => {
        queries++;
        const rows = socket.url().includes("nos.lol") ? adverts
          : socket.url().includes("relay.snort.social") ? backup : null;
        if (!rows) return socket.close();
        const [, id] = JSON.parse(message);
        for (const advert of rows) socket.send(JSON.stringify(["EVENT", id, advert]));
        socket.send(JSON.stringify(["EOSE", id]));
      });
    },
  );
  await page.routeWebSocket(fixture.content, (socket) => {
    if (negative) {
      const relay = new WebSocket("wss://" + host + "/ws", { rejectUnauthorized: false });
      relay.on("error", () => socket.close());
      relay.on("message", (packet) => socket.send(packet));
      socket.onClose(() => relay.close());
      socket.onMessage((packet) => {
        if (relay.readyState === WebSocket.OPEN) relay.send(packet);
        else relay.once("open", () => relay.send(packet));
      });
      return;
    }
    socket.onMessage((message) => {
      const reply = Buffer.from(message);
      reply.fill(4, 26, 58);
      socket.send(reply);
    });
  });
  await page.evaluate(() => {
    Date.now = () => 1700000000000;
  });
  for (let i = 0; i < 2; i++) {
    assert.equal(
      await page.evaluate((id) => globalThis.checkVeil("testnet", "ключ", "", id), negative ? pin : ""),
      negative ? "verified" : new URL(fixture.content).host,
    );
    assert.equal(queries, 3);
  }
  if (!pin) {
    const first = signedEndpoint("before-restart", 1);
    const second = signedEndpoint("after-restart", 2);
    const attempts = [];
    let rotated = false;
    await page.routeWebSocket(/^wss:\/\/(before|after)-restart\.trycloudflare\.com\/ws$/, socket => {
      attempts.push(socket.url());
      if (rotated && socket.url() === first.content) return socket.close();
      socket.onMessage(message => {
        const reply = Buffer.from(message);
        reply.fill(4,26,58);
        socket.send(reply);
      });
    });
    await page.evaluate(() => sessionStorage.clear());
    const discover = () => page.evaluate(() => globalThis.checkVeil("testnet", "ключ", ""));
    adverts = [first];
    assert.equal(await discover(),new URL(first.content).host);
    rotated = true;
    adverts = [second,first];
    assert.equal(await discover(),new URL(second.content).host);
    assert.equal(await discover(),new URL(second.content).host);
    assert.equal(queries,9);
    assert.deepEqual(attempts,[first.content,first.content,second.content,second.content]);
    console.log("Chrome refreshed the cached tunnel after a seed restart");
    await page.evaluate(() => sessionStorage.clear());
    adverts = [];
    backup = [second];
    assert.equal(await discover(),new URL(second.content).host);
    assert.equal(queries,16);
    console.log("Chrome found the seed through the last fallback relay");
    await page.evaluate(() => sessionStorage.clear());
    adverts = [signedEndpoint("before-restart", 3)];
    backup = [signedEndpoint("after-restart", 4)];
    attempts.length = 0;
    assert.equal(await discover(),new URL(second.content).host);
    assert.deepEqual(attempts,[first.content,second.content]);
    assert.equal(queries,23);
    console.log("Chrome recovered through backup discovery after a dead primary tunnel");
    await page.evaluate(() => sessionStorage.clear());
    adverts = backup = null;
    assert.equal(await discover(),"relays");
    backup = [];
    assert.equal(await discover(),"empty");
    console.log("Distinguished unavailable relays from a completed empty subscription");
  }
  if (negative) {
    await page.evaluate(([host,pin])=>{
      globalThis.events = [];
      globalThis.startVeil("testnet", "", "wss://" + host + "/ws", pin,
        state => globalThis.events.push(state));
    }, [host,pin]);
    await page.waitForFunction(()=>globalThis.events.length>=3, null, {timeout: 35000});
    assert.deepEqual(await page.evaluate(()=>globalThis.events), ["online","retrying","online"]);
    const until = Date.now()+26000;
    while (replies < 2 && Date.now()<until) await new Promise(resolve=>setTimeout(resolve,100));
    assert.equal(replies,2);
    await page.evaluate(()=>globalThis.stopVeil());
    await new Promise(resolve=>setTimeout(resolve,1500));
    assert.equal(attempt,8);
    assert.deepEqual(await page.evaluate(()=>globalThis.events), ["online","retrying","online"]);
  }
  const profile = (create, password = "sample-test-pass") =>
    page.evaluate(
      ([create, password]) => globalThis.profileCheck(create, password),
      [create, password],
    );
  assert.equal(await profile(false), "missing");
  // Seed an UNMINED profile rather than going through the worker's create path.
  // That path mines proof-of-work at the production target, which takes minutes:
  // it stalled this stand past the Dart side's 35 s stage budget and the page was
  // torn down mid-create. The subject here is the wire, not PoW, and
  // unlock_profile accepts an unmined record. Every assertion below is unchanged.
  // An isolated stand may supply an ephemeral mined fixture to exercise a
  // hybrid master after a real vault reopen at a nonzero mailbox epoch.
  const hybrid = process.env.XVEIL_TEST_HYBRID
    ? JSON.parse(readFileSync(process.env.XVEIL_TEST_HYBRID, "utf8")) : null;
  const seedProfile = (client,password,hybrid=null) => client.evaluate(async ([password, hybrid]) => {
    const proto = await import("./protocol/veil.js");
    await proto.default();
    const record = hybrid
      ? proto.create_hybrid_profile_for_seed(password, Uint8Array.from(hybrid.seed), Uint8Array.from(hybrid.nonce))
      : proto.create_profile(password);
    const opened = proto.unlock_profile(password, record);
    // Profile exposes the id as bytes; identity_hex belongs to Credential.
    const hex = Array.from(opened.id())
      .map((b) => b.toString(16).padStart(2, "0"))
      .join("");
    const epoch = hybrid && proto.seal_checkpoint(1n, 0n, 691200n, opened.checkpoint_key());
    opened.free();
    await new Promise((resolve, reject) => {
      const req = indexedDB.open("xveil-browser-test-v1", 1);
      req.onupgradeneeded = () => req.result.createObjectStore("vault");
      req.onsuccess = () => {
        const db = req.result;
        const tx = db.transaction("vault", "readwrite");
        tx.objectStore("vault").put(record, "identity");
        if (epoch) tx.objectStore("vault").put(epoch, "epoch");
        tx.oncomplete = () => { db.close(); resolve(); };
        tx.onabort = () => reject(Error("seed"));
      };
      req.onerror = () => reject(Error("seed"));
    });
    return hex;
  }, [password, hybrid]);
  const id = await seedProfile(page,"sample-test-pass",hybrid);
  assert.match(id, /^[a-f0-9]{64}$/);
  assert.equal(await profile(true), "exists");
  assert.equal(await profile(false, "wrong-password"), "invalid");
  if (negative) {
    const login = async (password) => page.evaluate(([host,pin,password]) =>
      new Promise(resolve=>globalThis.loginVeil("",pin,password,state=>{
        if (state === "online") return globalThis.publishVeil();
        if (state === "published") {
          globalThis.results = [];
          return globalThis.findVeil("bad");
        }
        if (state.startsWith("lookup:")) {
          const n = globalThis.results.push(state.slice(7));
          if (n < 9) return globalThis.findVeil(n === 4 ? "0".repeat(64) : pin);
          return;
        }
        if (state === "chat:available") return globalThis.sendVeil("0".repeat(64),"request");
        if (state === "chat:failed" && !globalThis.retried) {
          globalThis.retried = true;
          return globalThis.sendVeil(pin,"request");
        }
        if (state === "chat:waiting" || state === "chat:sent:Привет из браузера") return;
        if (state === "chat:ready") return globalThis.sendVeil(pin,"message","Привет из браузера");
        if (state.startsWith("chat:lines:")) {
          if (JSON.parse(state.slice(11)).at(-1)?.b !== "Ответ из Veil") return;
          state = "published";
        }
        globalThis.stopVeil();
        resolve(state);
      },"testnet","ключ")),[host,pin,password]);
    assert.equal(await login("incorrect"),"invalid");
    assert.equal(attempt,8);
    assert.equal(await login("sample-test-pass"),"unconfirmed");
    // The node closes after refusing the replayed client proof. Only the
    // following attempts deliver an invalid peer proof to the browser.
    assert.equal(await login("sample-test-pass"),"retrying:interrupted");
    assert.ok(replayed);
    assert.equal(await login("sample-test-pass"),"rejected");
    assert.ok(replayedPeer);
    assert.equal(await login("sample-test-pass"),"rejected");
    assert.equal(await login("sample-test-pass"),"published");
    assert.deepEqual(await page.evaluate(()=>globalThis.results),
      ["badid","missing","invalid","invalid","invalid","unsupported","registry","certificate",process.env.VEIL_TEST_PIN]);
    assert.equal(identities.length,5);
    assert.equal(new Set(identities).size,1);
    assert.notEqual(identities[0],id);
    assert.equal(attempt,13);
    assert.ok(!confirmations.includes(11) && !confirmations.includes(12));
  }
  if (process.env.PAIR_TARGET) {
    const target=process.env.PAIR_TARGET;
    const discoverPair = !!process.env.VEIL_ROTATION;
    await page.evaluate(([host,pin,discover])=>{
      globalThis.events=[];
      globalThis.loginVeil(discover ? "" : "wss://"+host+"/ws",pin,"sample-test-pass",s=>{
        globalThis.events.push(s);
        if(s==="online") globalThis.publishVeil();
      }, "testnet", "pair-fixture", (id,invite)=>{globalThis.share={id,invite};});
    },[host,pin,discoverPair]);
    const wait = async event=>{
      try { await page.waitForFunction(e=>globalThis.events.includes(e),event,{timeout:15000}); }
      catch {throw Error("Expected "+event+"; got "+await page.evaluate(()=>globalThis.events.map(s=>s.slice(0,22))));}
    };
    await wait("published");
    if (discoverPair) {
      assert.deepEqual(seedAttempts,["old"]);
      console.log("PASS authenticated pair through keyed fallback discovery");
    }
    const share=await page.evaluate(()=>globalThis.share);
    assert.equal(share.id,id);
    const resolved=await page.evaluate(uri=>globalThis.veilContactId(uri),process.env.PAIR_INVITE);
    assert.equal(resolved,target);
    writeFileSync(process.env.PAIR_ID+".invite",share.invite,{flag:"wx"});
    writeFileSync(process.env.PAIR_ID,id,{flag:"wx"});
    await page.evaluate(t=>{
      globalThis.findVeil("bad");
      globalThis.findVeil("0".repeat(64));
      globalThis.clearVeilSelection();
      globalThis.findVeil(t);
    },target);
    await wait("chat:available");
    assert.equal(await page.evaluate(()=>globalThis.events.filter(e=>e.startsWith("lookup:")).length),1);
    const send=(action,body="")=>page.evaluate(a=>globalThis.sendVeil(...a),[target,action,body]);
    await send("request");
    await wait("chat:ready");
    await send("message","Hello from Chrome");
    await page.waitForFunction(()=>{
      const latest=globalThis.events.findLast(e=>e.startsWith("chat:lines:"));
      if (!latest) return false;
      const lines=JSON.parse(latest.slice(11));
      return lines.some(m=>m.mine && m.delivered) && lines.some(m=>!m.mine && m.b==="Hello from native");
    },null,{timeout:25000}).catch(async e=>{
      console.error(await page.evaluate(()=>globalThis.events.map(v=>v.startsWith("chat:lines:")?
        JSON.parse(v.slice(11)).map(m=>[m.mine,m.delivered,m.b.length]):v.slice(0,14))));
      throw e;
    });
    if (process.env.XVEIL_TEST_FILE_LOSS) {
      assert.deepEqual([...textLosses],["QA dropped text receipt","QA repeated text"]);
      console.log("Native peer confirmed the original text ID again after a lost receipt");
    }
    const callDialog=page.locator("dialog.xv-call");
    await page.evaluate(id=>globalThis.dialVeil(id,false),target);
    await callDialog.getByRole("button",{name:"Позвонить",exact:true}).click({timeout:8000});
    await callDialog.waitFor({state:"detached",timeout:12000});
    const nativeText = () => JSON.parse(globalThis.events.findLast(e=>e.startsWith("chat:lines:")).slice(11)).find(l=>l.b==="Hello from native");
    const textId = (await page.evaluate(nativeText)).i;
    for (const [emoji, expected] of [["🔥","👍"],["",""]]) {
      await send("react", JSON.stringify({id:textId,emoji}));
      if (emoji) {
        await callDialog.getByText("Входящий видеозвонок",{exact:true}).waitFor({timeout:12000});
        await callDialog.getByRole("button",{name:"Отклонить",exact:true}).click();
        console.log("WebRTC challenge and decline in both directions");
        if(process.env.PAIR_RTC) await nativeMedia(browser,page,id,process.env.PAIR_RTC);
      }
      await page.waitForFunction(([id,own,peer])=>{
        const lines=JSON.parse(globalThis.events.findLast(e=>e.startsWith("chat:lines:")).slice(11));
        return lines.some(l=>l.i===id && l.ownEmoji===own && l.peerEmoji===peer);
      },[textId,emoji,expected],{timeout:20000});
    }
    console.log("Both peers added and removed reactions");
    const sample = Buffer.from(Array.from({length:131072},(_,i)=>i%256)).toString("base64");
    await send("file", JSON.stringify({name:"browser.bin",data:sample}));
    await page.waitForFunction(data=>{
      const latest=globalThis.events.findLast(e=>e.startsWith("chat:lines:"));
      const lines=JSON.parse(latest.slice(11));
      return lines.some(m=>m.mine && m.delivered && m.b==="browser.bin") &&
        lines.some(m=>!m.mine && m.b==="native.bin" && m.data===data);
    },sample,{timeout:30000});
    if(process.env.XVEIL_TEST_FILE_LOSS){
      assert.deepEqual([...losses],["QA dropped file part","QA dropped file receipt"]);
      console.log("Recovered dropped file part and receipt");
    }
    console.log("File bytes and delivery receipts matched");
    const large=Buffer.from(Array.from({length:280017},(_,i)=>i%251));
    const findOffer = async ready => (await page.waitForFunction(ready=>{
      const latest=globalThis.events.findLast(e=>e.startsWith("chat:lines:"));
      return JSON.parse(latest.slice(11)).find(l=>l.b==="native-large.bin" && (!ready || l.available))?.i;
    },ready,{timeout:35000})).jsonValue();
    const mid=await findOffer(false);
    await send("fetch",mid);
    assert.equal(await findOffer(true),mid);
    const download=page.waitForEvent("download");
    await send("save",mid);
    assert.deepEqual(readFileSync(await (await download).path()),large);
    console.log("Browser verified native content");
    await send("offer",JSON.stringify({name:"browser-large.bin",data:large.toString("base64")}));
    await page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:lines:") &&
      JSON.parse(e.slice(11)).some(l=>l.b==="browser-large.bin" && l.delivered)));
    writeFileSync(process.env.PAIR_ID+".note","ok");
    for(let i=0;i<240 && !existsSync(process.env.PAIR_ID+".deltaStored");i++) await page.waitForTimeout(100);
    assert.ok(existsSync(process.env.PAIR_ID+".deltaStored"));
    await expectEvent(page,"chat:documents:[]");
    await page.evaluate(id=>globalThis.findVeil(id),target);
    try {
      await page.waitForFunction(()=>globalThis.events.filter(e=>e==="chat:documents:[]").length>=2,null,{timeout:15000});
    } catch {
      throw Error("Reopen note: "+await page.evaluate(()=>globalThis.events.map(e=>e.startsWith("lookup:") && e.length<32?e:e.split(":")[0]).slice(-20)));
    }
    assert.equal(await page.evaluate(()=>globalThis.events.some(e=>e.startsWith("chat:documents:") && JSON.parse(e.slice(15)).length)),false);
    writeFileSync(process.env.PAIR_ID+".checkedNote","ok");
    const noteVisible=()=>page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:documents:") &&
      JSON.parse(e.slice(15)).some(n=>n.text==="Заметка из xVeil 🔒 + правка")),null,{timeout:16000});
    await noteVisible();
    await page.evaluate(id=>{globalThis.events=[];globalThis.findVeil(id);},target);
    await noteVisible();
    console.log("Verified native encrypted note invitation and history");
    const noteVersion=await page.evaluate(()=>JSON.parse(globalThis.events.findLast(e=>e.startsWith("chat:documents:")).slice(15))[0].version);
    await page.evaluate(()=>globalThis.events=[]);
    await send("note",JSON.stringify({id:"d".repeat(64),version:noteVersion,body:"Из браузера"}));
    await page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:documents:") &&
      JSON.parse(e.slice(15)).some(n=>n.text==="Заметка из xVeil 🔒 + правка\nИз браузера" && !n.waiting)),null,{timeout:16000});
    console.log("Verified note edit and native transport receipt");
    writeFileSync(process.env.PAIR_ID+".noteOpened","ok");
    const mergedNote=()=>page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:documents:") &&
      JSON.parse(e.slice(15)).some(n=>n.text.includes("Из браузера") && n.text.includes(" + ещё"))),null,{timeout:16000});
    await mergedNote();
    await page.evaluate(id=>{globalThis.events=[];globalThis.findVeil(id);},target);
    await mergedNote();
    console.log("Verified concurrent note changes survive reopening");
    writeFileSync(process.env.PAIR_ID+".mergedNote","ok");
    await expectEvent(page,"chat:documents:[]");
    await page.evaluate(id=>{globalThis.events=[];globalThis.findVeil(id);},target);
    await expectEvent(page,"chat:documents:[]");
    console.log("Verified signed note revocation survives reload of dialog");
    {
      const owned=async text=>(await page.waitForFunction(text=>{
        const state=globalThis.events.findLast(e=>e.startsWith("chat:documents:"));
        return state && JSON.parse(state.slice(15)).find(d=>d.text===text && !d.waiting && d.editable);
      },text,{timeout:24000})).jsonValue();
      await send("note",JSON.stringify({peer:target,create:{kind:"note",role:"editor"}}));
      const first=await owned("");
      await send("note",JSON.stringify({id:first.id,version:first.version,body:"Browser owner"}));
      let doc=await owned("Browser owner");
      for(const access of ["viewer","revoke"]){
        await send("note",JSON.stringify({id:doc.id,version:doc.version,access}));
        doc=await (await page.waitForFunction(access=>{
          const state=globalThis.events.findLast(e=>e.startsWith("chat:documents:"));
          return state && JSON.parse(state.slice(15)).find(d=>d.text==="Browser owner" && !d.waiting && d.access===access);
        },access,{timeout:24000})).jsonValue();
      }
      console.log("Verified native receipt of browser invite and edit");
    }
    await page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
      JSON.parse(e.slice(12)).some(r=>r.name==="Тест №2" && r.channels.map(c=>c.name).join()==="general")),null,{timeout:42000});
    assert.equal(await page.evaluate(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
      JSON.parse(e.slice(12)).some(r=>r.messages?.length))),false);
    writeFileSync(process.env.PAIR_ID+".checked","ok");
    console.log("Corrupt second channel signature suppressed both messages");
    await page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
      JSON.parse(e.slice(12)).some(r=>r.name==="Тест №3" && r.channels.map(c=>c.name).join()==="general,дизайн")),null,{timeout:35000});
    assert.equal(await page.evaluate(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
      JSON.parse(e.slice(12)).some(r=>r.name==="Тест №3" && r.messages.length))),false);
    writeFileSync(process.env.PAIR_ID+".wrongMember","ok");
    const complete=process.env.PAIR_ID+".complete";
    for(let i=0;i<420 && !existsSync(complete);i++) await new Promise(resolve=>setTimeout(resolve,100));
    assert.ok(existsSync(complete));
    await page.waitForFunction(()=>{
      // Scan every snapshot, not only the last: the browser's latest event may be a
      // partial refresh of one space, and the property is about the set it has shown.
      const shown=globalThis.events.filter(e=>e.startsWith("chat:spaces:"))
        .flatMap(e=>JSON.parse(e.slice(12)));
      if(!shown.length) return false;
      // The channel list is viewer-aware now: a space the browser may not write in
      // legitimately lists no channels. Requiring "general" on EVERY root asserted the
      // old behaviour, where a non-member saw them anyway. Require it where the
      // browser may write - that is the property, not a relaxation.
      const writable=shown.filter(r=>r.write);
      return writable.length>0 && writable.every(r=>r.channels?.[0]?.name==="general") &&
        shown.some(r=>r.name==="Тест №1" && r.desc==="Короткий") &&
        shown.some(r=>r.name==="Тест №2" && r.desc==="Длинный 🌍".repeat(220) && r.messages.map(row=>row.body).join()==="Первое 🔐,Второе");
    },null,{timeout:17000});
    // An INLINE channel attachment must reach the page with its bytes. It has to be
    // image-shaped: the legacy inline shape requires positive dimensions, and a file
    // without them is refused by the native decoder, failing the whole channel read.
    await page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
      JSON.parse(e.slice(12)).some(r=>r.messages.some(m=>m.body==="Второе" &&
        m.attachment && m.attachment.name==="pic.png" && m.attachment.size===4 &&
        m.attachment.data==="AQIDBA=="))),null,{timeout:17000});
    console.log("PASS inline channel attachment reached the browser");
    await page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
      JSON.parse(e.slice(12)).some(r=>r.name==="Тест №3" && !r.write && r.messages.length===4 &&
        new Set(r.messages.map(m=>m.author)).size===2 && r.messages.filter(m=>!m.owner && !m.mine).map(m=>m.body).join()==="От участника,Ещё от участника")),null,{timeout:12000});
    console.log("Verified two native authors with independent message chains");
    console.log("Verified native Space signatures, policy and decrypted two channel messages");
    await page.evaluate(id=>{
      globalThis.events=[];
      globalThis.clearVeilSelection();
      globalThis.findVeil(id);
    },target);
    await page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
      JSON.parse(e.slice(12)).some(r=>r.messages?.[1]?.body==="Второе")),null,{timeout:10000});
    console.log("Reopened signed channel profiles after rechecking contact");
    const scopedDownload=page.waitForEvent("download",{timeout:15000});
    const asked=await page.evaluate(()=>{
      const view=JSON.parse(globalThis.events.findLast(e=>e.startsWith("chat:spaces:")).slice(12));
      const space=view.find(s=>s.messages.some(m=>m.attachment?.reference));
      const ref=space.messages.find(m=>m.attachment?.reference);
      return globalThis.fetchVeilReference(ref.attachment.cid,space.gid);
    });
    assert.equal(asked,true);
    const downloaded=await scopedDownload;
    assert.equal(downloaded.suggestedFilename(),"space-reference.bin");
    assert.deepEqual(readFileSync(await downloaded.path()),Buffer.from(Array.from({length:12017},(_,i)=>i%241)));
    assert.ok(!await page.evaluate(()=>globalThis.events.some(e=>e.startsWith("chat:lines:") && e.includes("space-reference.bin"))));
    console.log("PASS native group download without direct chat entry");
    for(const body of ["Ответ из Chrome","Ещё один"]){
      const {gid,audience,write:[channel]}=await page.evaluate(()=>JSON.parse(globalThis.events.findLast(e=>e.startsWith("chat:spaces:")).slice(12)).find(s=>s.write));
      await send("channel",JSON.stringify({gid,audience,channel,body}));
      await page.waitForFunction(body=>JSON.parse(globalThis.events.findLast(e=>e.startsWith("chat:spaces:")).slice(12)).some(s=>s.messages.some(m=>m.mine && m.body===body)),body,{timeout:8000});
      await page.evaluate(id=>{globalThis.events=[];globalThis.clearVeilSelection();globalThis.findVeil(id);},target);
      await page.waitForFunction(body=>globalThis.events.some(e=>e.startsWith("chat:spaces:") && JSON.parse(e.slice(12)).some(s=>s.messages.some(m=>m.mine && m.body===body))),body,{timeout:8000});
    }
    console.log("Signed and reopened two channel replies");
    await page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
      JSON.parse(e.slice(12)).some(s=>s.messages.length===5 && s.messages.filter(m=>m.mine).length===2 &&
        s.messages.some(m=>!m.mine && m.body==="Принято"))),null,{timeout:16000});
    console.log("Merged native return snapshot without duplicating local channel replies");
    writeFileSync(process.env.PAIR_ID+".merged","ok");
    await page.waitForFunction(()=>{
      const views=globalThis.events.filter(e=>e.startsWith("chat:spaces:"))
        .map(e=>JSON.parse(e.slice(12)).find(s=>s.name==="Тест №2")).filter(Boolean);
      return views.some(v=>v.posts?.[0]?.body==="Публикация" && v.posts[0].reactions?.[0]?.emoji==="👍") &&
        views.some(v=>v.posts?.[0]?.edited && v.posts[0].body==="Исправлено" && v.posts[0].reactions?.[0]?.emoji==="👍") &&
        views.at(-1)?.posts?.length===0;
    },null,{timeout:36000});
    console.log("Verified publication, edit and permanent removal");
    await page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
      JSON.parse(e.slice(12)).some(s=>s.messages.length===7 && s.posts?.length===0 &&
        s.messages.some(m=>m.body==="Отдельное сообщение") &&
        s.messages.some(m=>m.body==="Длинная запись "+"я".repeat(950)))),null,{timeout:24000});
    console.log("Verified native compact and chunked channel deltas");
    const moderated = () => page.waitForFunction(()=>globalThis.events.some(e=>
      e.startsWith("chat:spaces:") && JSON.parse(e.slice(12)).some(s=>s.name==="Тест №2" &&
        s.messages.some(m=>m.body==="Отдельное сообщение" && m.reactions?.[0]?.emoji==="🔥" &&
          m.reactions[0].count===1 && !m.reactions[0].mine) &&
        s.messages.length===6 && s.posts?.length===0 && s.messages.some(m=>m.mine && m.body==="Ещё один") &&
        !s.messages.some(m=>m.body==="Ответ из Chrome"))),null,{timeout:16000});
    await moderated();
    await page.evaluate(id=>{globalThis.events=[];globalThis.clearVeilSelection();globalThis.findVeil(id);},target);
    await moderated();
    console.log("Owner moderation and encrypted channel reaction survived reopen and kept the next reply");
    const memberUpdate=()=>page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
      JSON.parse(e.slice(12)).some(s=>s.name==="Тест №3" && s.messages.length===5 &&
        s.messages.some(m=>!m.owner && !m.mine && m.body==="Обновление участника"))),null,{timeout:16000});
    await memberUpdate();
    await page.evaluate(id=>{globalThis.events=[];globalThis.clearVeilSelection();globalThis.findVeil(id);},target);
    await memberUpdate();
    console.log("Verified third participant delta and reopened encrypted history");
    const publicationSpace=()=>page.evaluate(()=>JSON.parse(globalThis.events.findLast(e=>e.startsWith("chat:spaces:")).slice(12)).find(s=>s.name==="Тест №2"));
    for(let i=0;i<2;i++){
      const space=await publicationSpace();
      assert.equal(space.publish,true);
      assert.equal(space.public,process.env.XVEIL_TEST_PUBLIC_POSTS==="1");
      await send("post",JSON.stringify({gid:space.gid,audience:space.audience,title:"Из браузера",body:"Публикация "+i}));
      const posted=()=>page.waitForFunction(count=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
        JSON.parse(e.slice(12)).some(s=>s.name==="Тест №2" && s.posts?.length===count &&
          s.posts.some(p=>p.body==="Публикация "+(count-1)))),i+1,{timeout:16000});
      await posted();
      await page.evaluate(id=>{globalThis.events=[];globalThis.clearVeilSelection();globalThis.findVeil(id);},target);
      await posted();
      await memberUpdate();
    }
    console.log("Verified browser publication chain across reopen");
    const originals=await publicationSpace();
    assert.equal(originals.react,true);
    const reacted=originals.messages.find(m=>m.body==="Отдельное сообщение");
    const publicThread=process.env.XVEIL_TEST_PUBLIC_POSTS==="1";
    async function react(kind,target,emoji,previous=null,publicReaction=false,previousPublic=null){
      await send("groupReaction",JSON.stringify({kind,target,emoji,previous,publicReaction,previousPublic,
        gid:originals.gid,audience:originals.audience}));
      await page.waitForFunction(([kind,target,emoji])=>{
        const space=JSON.parse(globalThis.events.findLast(e=>e.startsWith("chat:spaces:")).slice(12)).find(s=>s.name==="Тест №2");
        const item=space[kind==="message"?"messages":"posts"].find(row=>row.id===target);
        return (item.reactions?.find(r=>r.mine)?.emoji??"")===emoji;
      },[kind,target,emoji],{timeout:10000});
    }
    await react("message",reacted.id,"👍");
    await react("message",reacted.id,"","👍");
    if(publicThread){
      await react("spacePost",id+":0","👍",null,true);
      await react("spacePost",id+":0","🔥","👍",true,"👍");
      await page.evaluate(id=>{globalThis.events=[];globalThis.clearVeilSelection();globalThis.findVeil(id);},target);
      await page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
        JSON.parse(e.slice(12)).some(s=>s.posts?.some(p=>p.myPublicReaction==="🔥"))));
      await memberUpdate();
      await react("spacePost",id+":0","","🔥",true,"🔥");
    }
    await react("spacePost",id+":0","❤️");
    assert.ok(!(await publicationSpace()).posts.some(p=>p.myPublicReaction));
    console.log("Verified browser channel reaction, removal and separate publication reaction");
    const edit={gid:originals.gid,audience:originals.audience,operation:"edit",target:id+":0",revision:0,title:"Новый заголовок",body:"Новый текст"};
    const remove={gid:originals.gid,audience:originals.audience,operation:"delete",target:id+":1",revision:1,title:"",body:""};
    const revised=count=>page.waitForFunction(count=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
      JSON.parse(e.slice(12)).some(s=>s.name==="Тест №2" && s.posts?.length===count &&
        s.posts.some(p=>p.revision===2 && p.edited && p.body==="Новый текст" && p.reactions?.some(r=>r.mine && r.emoji==="❤️")))),count,{timeout:16000});
    const refused=async draft=>{
      await page.evaluate(()=>{globalThis.events=globalThis.events.filter(e=>e!=="chat:failed");});
      await send("post",JSON.stringify(draft));
      await wait("chat:failed");
    };
    await refused({...edit,audience:"0".repeat(64)});
    await refused({...edit,target:target+":0"});
    await send("post",JSON.stringify(edit));
    await revised(2);
    await refused({...edit,body:"Устаревшая версия"});
    await send("post",JSON.stringify(remove));
    await revised(1);
    await page.evaluate(id=>{globalThis.events=[];globalThis.clearVeilSelection();globalThis.findVeil(id);},target);
    await revised(1);
    await memberUpdate();
    await refused({...edit,target:remove.target,revision:1});
    await page.evaluate(()=>{globalThis.events=globalThis.events.filter(e=>e!=="chat:failed");});
    console.log("Verified edit, tombstone, stale and foreign draft rejection after reopen");
    const discuss=(comment,body,publicComment=false)=>send("channel",JSON.stringify({gid:originals.gid,audience:originals.audience,comment,body,publicComment}));
    assert.equal((await publicationSpace()).comment,true);
    await discuss(remove.target,"К удалённому");
    await wait("chat:failed");
    await page.evaluate(()=>{globalThis.events=globalThis.events.filter(e=>e!=="chat:failed");});
    const waitDiscussion=body=>page.waitForFunction(body=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
      JSON.parse(e.slice(12)).some(s=>s.name==="Тест №2" && s.posts?.some(p=>p.comments?.some(c=>c.body===body)) &&
        !s.messages.some(m=>m.body===body))),body,{timeout:24000});
    for(const body of ["Первый отзыв","Второй отзыв"]){
      await discuss(edit.target,body,publicThread);
      await waitDiscussion(body);
    }
    await waitDiscussion("Ответ владельца");
    if(publicThread) assert.ok((await publicationSpace()).posts[0].reactions.some(r=>r.emoji==="👏" && r.publicCount===1));
    assert.equal(await page.evaluate(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
      JSON.parse(e.slice(12)).some(s=>s.posts?.some(p=>p.comments?.some(c=>c.body==="Ответ владельца" && c.public))))),publicThread);
    await waitDiscussion("Исправленный ответ");
    await page.waitForFunction(()=>{
      const latest=JSON.parse(globalThis.events.findLast(e=>e.startsWith("chat:spaces:")).slice(12));
      const rows=latest.find(s=>s.name==="Тест №2").posts[0].comments;
      return rows.length===2 && rows.every(c=>c.mine);
    });
    await page.evaluate(id=>{globalThis.events=[];globalThis.clearVeilSelection();globalThis.findVeil(id);},target);
    await waitDiscussion("Второй отзыв");
    await memberUpdate();
    assert.equal((await publicationSpace()).posts[0].comments.length,2);
    console.log("Verified encrypted post discussion, revisions and deletion isolated from channel history");
    const discussionRows=async()=> (await publicationSpace()).posts[0].comments;
    const firstComment=(await discussionRows()).find(c=>c.body==="Первый отзыв");
    const secondComment=(await discussionRows()).find(c=>c.body==="Второй отзыв");
    assert.equal(!!firstComment.public,publicThread);
    assert.equal(!!secondComment.public,publicThread);
    const respond=(operation,c,body)=>send("channel",JSON.stringify({
      gid:originals.gid,audience:originals.audience,comment:edit.target,target:c.id,revision:c.revision,operation,body,publicComment:operation!=="reply" && publicThread
    }));
    await respond("reply",firstComment,"Ответ из браузера");
    await waitDiscussion("Ответ из браузера");
    const privateReply=(await discussionRows()).find(c=>c.body==="Ответ из браузера");
    for(const [operation,c,publish] of [["reply",privateReply,true],["edit",firstComment,!publicThread]]){
      await send("channel",JSON.stringify({
        gid:originals.gid,audience:originals.audience,comment:edit.target,target:c.id,revision:c.revision,
        operation,body:"Недопустимое изменение видимости",publicComment:publish
      }));
      await wait("chat:failed");
      await page.evaluate(()=>{globalThis.events=globalThis.events.filter(e=>e!=="chat:failed");});
    }
    await respond("edit",firstComment,"Исправленный отзыв");
    await waitDiscussion("Исправленный отзыв");
    await respond("edit",firstComment,"Устаревший отзыв");
    await wait("chat:failed");
    await page.evaluate(()=>{globalThis.events=globalThis.events.filter(e=>e!=="chat:failed");});
    await respond("delete",secondComment,"");
    await page.waitForFunction(()=>{
      const latest=JSON.parse(globalThis.events.findLast(e=>e.startsWith("chat:spaces:")).slice(12));
      const rows=latest.find(s=>s.name==="Тест №2").posts[0].comments;
      return rows.length===2 && rows.some(c=>c.edited && c.body==="Исправленный отзыв");
    });
    await page.evaluate(id=>{globalThis.events=[];globalThis.clearVeilSelection();globalThis.findVeil(id);},target);
    await waitDiscussion("Исправленный отзыв");
    await memberUpdate();
    const surviving=await discussionRows();
    assert.equal(surviving.length,2);
    assert.equal(surviving.filter(c=>c.public).length,publicThread?1:0);
    assert.ok(!surviving.find(c=>c.replyTo)?.public);
    assert.ok(surviving.some(c=>c.replyTo===firstComment.id && c.body==="Ответ из браузера"));
    console.log("Browser comment reply, revision and deletion survived reopening");
    if(process.env.XVEIL_TEST_FILE_LOSS){
      assert.deepEqual([...stalled].sort(),["QA stalled transfers 25","QA stalled transfers 29"]);
    }
    if(publicThread){
      let channelId, folder;
      for(const action of ["createCategory","create","edit","archive","restore"]){
        const {audience,gid,manageChannels}=await publicationSpace();
        assert.ok(manageChannels);
        const name=action==="createCategory"?"Команда":action==="create"?"Вопросы":"Обсуждения";
        const category=action==="edit"?folder:undefined;
        await send("manageChannel",JSON.stringify({audience,gid,action,id:channelId,category,name,description:"Общий чат"}));
        await page.waitForFunction(([gid,audience])=>{
          const roots=JSON.parse(globalThis.events.findLast(e=>e.startsWith("chat:spaces:")).slice(12));
          return roots.some(s=>s.gid===gid && s.audience!==audience && s.manageChannels);
        },[gid,audience],{timeout:16000});
        const current=await publicationSpace();
        const row=current.manageChannels.find(c=>c.name===name);
        if(action==="createCategory"){
          assert.equal(row.kind,"category");
          folder=row.cid;
          assert.ok(!current.write.includes(folder));
          continue;
        }
        channelId??=row.cid;
        assert.equal(row.category,action==="create"?undefined:folder);
        assert.equal(row.cid,channelId);
        assert.equal(row.archived,action==="archive");
        assert.equal(current.channels.some(c=>c.id===channelId),!row.archived);
      }
      await page.evaluate(id=>{globalThis.events=[];globalThis.clearVeilSelection();globalThis.findVeil(id);},target);
      await waitDiscussion("Исправленный отзыв");
      await memberUpdate();
      const {channels}=await publicationSpace();
      const i=channels.findIndex(c=>c.id===folder && c.kind==="category");
      assert.ok(i>=0 && channels[i+1]?.id===channelId && channels[i+1].category===folder &&
        channels[i+1].name==="Обсуждения");
      await page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
        JSON.parse(e.slice(12)).some(s=>s.messages.some(m=>m.protected && m.body==="Только участникам"))),
        null,{timeout:35000});
      const mixed=await publicationSpace();
      const sealed=mixed.channels.find(c=>c.name==="Закрытый раздел");
      assert.ok(sealed?.protected && mixed.write.includes(sealed.id));
      const attachment=mixed.messages.find(m=>m.channel===sealed.id && m.body==="Только участникам").attachment;
      assert.equal(attachment.channelId,sealed.id);
      assert.ok(attachment.reference && attachment.channelEpoch>0);
      const ask=(channelId,epoch)=>page.evaluate(([cid,gid,ch,ep])=>
        globalThis.fetchVeilReference(cid,gid,ch,ep),[attachment.cid,mixed.gid,channelId,epoch]);
      assert.equal(await ask(),false);
      assert.equal(await ask(sealed.id,attachment.channelEpoch+1),false);
      const fileReady=page.waitForEvent("download",{timeout:35000});
      assert.equal(await ask(sealed.id,attachment.channelEpoch),true);
      const file=await fileReady;
      assert.equal(file.suggestedFilename(),"restricted.bin");
      assert.deepEqual(readFileSync(await file.path()),Buffer.from(Array.from({length:5119},(_,i)=>i%233)));
      console.log("PASS protected attachment with native scoped grant");
      for(const body of ["Закрытый ответ","Ещё один ответ"]){
        await send("channel",JSON.stringify({gid:mixed.gid,audience:mixed.audience,channel:sealed.id,body}));
        await page.waitForFunction(([channel,body])=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
          JSON.parse(e.slice(12)).some(s=>s.messages.some(m=>m.mine && m.protected &&
            m.channel===channel && m.body===body))),[sealed.id,body],{timeout:16000});
      }
      const privateId=mixed.messages.find(m=>m.channel===sealed.id && m.body==="Только участникам").id;
      const privateReaction=(emoji,previous)=>send("groupReaction",JSON.stringify({
        gid:mixed.gid,audience:mixed.audience,kind:"message",target:privateId,emoji,previous,
      }));
      await privateReaction("👍",null);
      const waitPrivate=mine=>page.waitForFunction(([id,mine])=>{
        const space=JSON.parse(globalThis.events.findLast(e=>e.startsWith("chat:spaces:")).slice(12)).find(s=>s.name==="Тест №2");
        const rows=space.messages.find(m=>m.id===id)?.reactions??[];
        return rows.some(r=>r.emoji==="🔥" && !r.mine) && rows.some(r=>r.emoji==="👍" && r.mine)===mine;
      },[privateId,mine],{timeout:35000});
      await waitPrivate(true);
      await privateReaction("","👍");
      await waitPrivate(false);
      console.log("PASS protected reactions in both directions and browser removal");
      console.log("Browser channel administration survived reopening and a native protected message decrypted");
    }else assert.equal((await publicationSpace()).manageChannels,undefined);
    const member=readFileSync(process.env.PAIR_ID+".member","utf8");
    const tripleStatus=()=>page.evaluate(()=>JSON.parse(globalThis.events.findLast(e=>e.startsWith("chat:spaces:")).slice(12)).find(s=>s.name==="Тест №3"));
    const locked=await tripleStatus();
    assert.deepEqual(locked.missing,[member]);
    assert.equal(locked.publish,false);
    await send("post",JSON.stringify({gid:locked.gid,audience:locked.audience,title:"",body:"Нет согласия"}));
    await wait("chat:failed");
    assert.equal((await tripleStatus()).posts.length,0);
    await page.evaluate(()=>{globalThis.events=globalThis.events.filter(e=>e!=="chat:failed");});
    await send("channel",JSON.stringify({gid:locked.gid,audience:locked.audience,channel:locked.channels[0].id,body:"Нет согласия"}));
    await wait("chat:failed");
    assert.equal((await tripleStatus()).messages.length,5);
    await page.evaluate(id=>{globalThis.events=[];globalThis.findVeil(id);},member);
    await wait("chat:available");
    // A queued ready event from the previous dialog must not count as
    // this member accepting the new invitation.
    await page.evaluate(id=>{
      globalThis.events=[];
      globalThis.sendVeil(id,"request","");
    },member);
    await wait("chat:ready");
    await page.evaluate(id=>{globalThis.events=[];globalThis.findVeil(id);},target);
    await memberUpdate();
    const triple=await tripleStatus();
    assert.deepEqual(triple.missing,[]);
    const [main,design]=triple.channels.map(c=>c.id);
    assert.deepEqual(triple.write,[main,design]);
    assert.notEqual(main,design);
    await page.evaluate(()=>{globalThis.events=[];});
    await send("channel",JSON.stringify({gid:triple.gid,audience:triple.audience,channel:"a".repeat(64),body:"Неверный канал"}));
    await wait("chat:failed");
    const image = await page.evaluate(() => {
      const canvas = document.createElement("canvas");
      canvas.width = canvas.height = 96;
      const ctx = canvas.getContext("2d");
      for(let x=0;x<96;x+=4) {
        ctx.fillStyle = x%8===0 ? "#0051ff" : "#ffd000";
        ctx.fillRect(x,0,4,96);
      }
      return {width:96,height:96,data:canvas.toDataURL("image/jpeg",0.8).split(",")[1]};
    });
    for(const [channel,body] of [[design,"Эскиз"],[main,"Ответ всей группе"],[design,"Макет"]]){
      await send("channel",JSON.stringify({gid:triple.gid,audience:triple.audience,channel,body,image:body==="Эскиз"?image:undefined}));
      await page.waitForFunction(([channel,body])=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
        JSON.parse(e.slice(12)).some(s=>s.name==="Тест №3" && s.messages.some(m=>m.mine && m.body===body && m.channel===channel))),[channel,body],{timeout:8000});
    }
    assert.equal((await tripleStatus()).messages.find(m=>m.mine && m.body==="Эскиз").attachment.data,image.data);
    console.log("Sent encrypted replies with an image across two channels to two native recipients");
    const receivedDirect=()=>page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
      JSON.parse(e.slice(12)).some(s=>s.name==="Тест №3" && s.messages.filter(m=>!m.protected).length===9 &&
        s.messages.some(m=>!m.owner && !m.mine && m.body==="Напрямую от участника"))),null,{timeout:16000});
    await receivedDirect();
    await page.evaluate(id=>{globalThis.events=[];globalThis.findVeil(id);},target);
    await receivedDirect();
    console.log("Verified direct member delivery to owner channel and durable history");
    if(publicThread){
      await page.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:spaces:") &&
        JSON.parse(e.slice(12)).some(s=>s.name==="Тест №3" &&
          s.channels.some(c=>c.name==="Канал администратора"))),null,{timeout:35000});
      const room=await tripleStatus();
      const section=room.channels.find(c=>c.name==="Канал администратора");
      assert.ok(section?.protected && room.write.includes(section.id));
      await send("channel",JSON.stringify({gid:room.gid,audience:room.audience,
        channel:section.id,body:"Ответ администратору"}));
    }
    await page.waitForFunction(member=>{
      const views=globalThis.events.filter(e=>e.startsWith("chat:spaces:"))
        .map(e=>JSON.parse(e.slice(12)).find(s=>s.name==="Тест №3")?.posts).filter(Boolean);
      return views.some(rows=>rows.length===2 &&
        rows.some(p=>p.owner && p.body==="Запись владельца") &&
        rows.some(p=>p.author===member && p.body==="Запись участника")) &&
        views.at(-1)?.length===1 && views.at(-1)[0].owner;
    },member,{timeout:24000});
    await page.evaluate(id=>{globalThis.events=[];globalThis.findVeil(id);},target);
    await receivedDirect();
    if(publicThread){
      assert.ok((await tripleStatus()).messages.some(m=>m.protected && m.mine && m.body==="Ответ администратору"));
      console.log("Verified restricted grant from second administrator and reply after reopen");
    }
    const posts=(await tripleStatus()).posts;
    assert.equal(posts.length,1);
    assert.equal(posts[0].body,"Запись владельца");
    console.log("Independent publication chains survived member deletion and reopen");
    const sibling=await browser.newPage({ignoreHTTPSErrors:true});
    await sibling.goto(page.url());
    await sibling.waitForSelector("flutter-view",{state:"attached"});
    const request=await sibling.evaluate(id=>globalThis.beginVeilPairing(id),target);
    assert.ok(request.startsWith("veil:device?"));
    const grantFile=process.env.PAIR_ID+".grant";
    writeFileSync(process.env.PAIR_ID+".request",request);
    const removed=()=>page.waitForFunction(()=>{
      const latest=globalThis.events.findLast(e=>e.startsWith("chat:spaces:"));
      if(!latest) return false;
      const spaces=JSON.parse(latest.slice(12));
      return spaces.some(s=>s.name==="Тест №2") && !spaces.some(s=>s.name==="Тест №3");
    },null,{timeout:16000});
    await removed();
    await page.evaluate(id=>{globalThis.events=[];globalThis.findVeil(id);},target);
    await removed();
    console.log("Owner withdrawal superseded concurrent member checkpoint");
    for(let i=0;i<320 && !existsSync(grantFile);i++) await new Promise(resolve=>setTimeout(resolve,100));
    const grant=readFileSync(grantFile,"utf8");
    const link=token=>sibling.evaluate(t=>globalThis.finishVeilPairing(t,"linked-test-password"),token);
    assert.equal(await link(grant.replace("v=1","v=2")),"invalid");
    assert.equal(await link(grant.replace(/doc=([a-zA-Z0-9_-])/,(_,c)=>"doc="+(c==="A"?"B":"A"))),"invalid");
    const response = await scanNativeReply(sibling, grant);
    assert.equal(await link(response),"linked");
    await sibling.reload();
    assert.equal(await sibling.evaluate(()=>globalThis.profileCheck(false,"linked-test-password")),target);
    const storedPin = await sibling.evaluate(async () => {
      const proto = await import("./protocol/veil.js");
      await proto.default();
      const sealed = await new Promise((resolve,reject) => {
        const db = indexedDB.open("xveil-browser-test-v1",1);
        db.onerror = () => reject(db.error);
        db.onsuccess = () => {
          const read = db.result.transaction("vault").objectStore("vault").get("identity");
          read.onsuccess = () => resolve(read.result);
          read.onerror = () => reject(read.error);
          db.result.close();
        };
      });
      const opened = proto.unlock_profile("linked-test-password",sealed);
      try { return Array.from(opened.device_group_pin()); }
      finally { opened.free(); }
    });
    const fields = new URLSearchParams(grant.split("?")[1]);
    assert.deepEqual(Buffer.from(storedPin),Buffer.concat([
      Buffer.from(fields.get("gid"),"hex"), Buffer.from(fields.get("mh"),"base64url"),
      fields.has("sd") ? Buffer.from(fields.get("sd"),"hex") : Buffer.alloc(32),
    ]));
    async function loginSibling(){
      await sibling.evaluate(([host,pin])=>{
        globalThis.events=[];
        globalThis.loginVeil("wss://"+host+"/ws",pin,"linked-test-password",s=>{
          globalThis.events.push(s);
          if(s==="online") globalThis.publishVeil();
        },"","",(id,invite,linked)=>globalThis.linked={id,linked});
      },[host,pin]);
      try {
        await sibling.waitForFunction(()=>globalThis.events.includes("published"),null,{timeout:16000});
      }catch{throw Error("Linked session: "+await sibling.evaluate(()=>globalThis.events.map(e=>e.split(":")[0])));}
      assert.deepEqual(await sibling.evaluate(()=>globalThis.linked),{id:target,linked:true});
    }
    await loginSibling();
    if(process.env.XVEIL_TEST_FILE_LOSS){
      assert.deepEqual(await sibling.evaluate(()=>globalThis.events.slice(0,2)),["retrying:interrupted","online"]);
    }
    const publisher=sibling.workers().find(w=>w.url().endsWith("/profile-worker.js"));
    await publisher.evaluate(async ()=>{
      const {Probe}=await import("./protocol/veil.js");
      const check=Probe.prototype.check_link, publish=Probe.prototype.publish;
      let requested=false;
      Probe.prototype.check_link=function(){
        requested=true;
        return check.call(this);
      };
      Probe.prototype.publish=function(now){
        globalThis.checkedPublication=requested && !this.link_pending();
        Probe.prototype.check_link=check;
        Probe.prototype.publish=publish;
        return publish.call(this,now);
      };
    });
    await sibling.evaluate(()=>globalThis.publishVeil());
    await sibling.waitForFunction(()=>globalThis.events.filter(e=>e==="published").length===2);
    assert.equal(await publisher.evaluate(()=>globalThis.checkedPublication),true);
    console.log("Browser linked to native identity and published device certificate");
    if(process.env.PAIR_LINKED_NOTE){
      const linkedNote=()=>sibling.waitForFunction(()=>globalThis.events.some(e=>
        e.startsWith("chat:documents:") && JSON.parse(e.slice(15)).some(n=>
          n.text==="Связанное устройство" && !n.waiting)));
      await sibling.evaluate(id=>globalThis.findVeil(id),member);
      await expectEvent(sibling,"chat:available");
      if (process.env.XVEIL_TEST_FILE_LOSS) await dropFirstAcceptance(publisher);
      const inviteStarted=Date.now();
      await sibling.evaluate(id=>globalThis.sendVeil(id,"request",""),member);
      await expectEvent(sibling,"chat:ready");
      if (process.env.XVEIL_TEST_FILE_LOSS) assert.ok(await publisher.evaluate(()=>globalThis.sameRequest));
      console.log("Linked editor acceptance ms",Date.now()-inviteStarted);
      const draft=await (await sibling.waitForFunction(()=>{
        const e=globalThis.events.findLast(e=>e.startsWith("chat:documents:"));
        return e && JSON.parse(e.slice(15)).find(n=>n.editable);
      })).jsonValue();
      await sibling.evaluate(([peer,{id,version}])=>globalThis.sendVeil(peer,"note",
        JSON.stringify({id,version,body:"Связанное устройство"})),[member,draft]);
      await linkedNote();
      await sibling.reload();
      await sibling.waitForSelector("flutter-view",{state:"attached"});
      await loginSibling();
      await sibling.evaluate(id=>globalThis.findVeil(id),member);
      await linkedNote();
      await sibling.evaluate(()=>globalThis.events=[]);
      writeFileSync(process.env.PAIR_ID+".linkedEdited","ok");
      const conflict=()=>sibling.waitForFunction(()=>globalThis.events.some(e=>
        e.startsWith("chat:documents:") && JSON.parse(e.slice(15)).some(n=>
          n.text==="Связанное устройство" && n.conflict && !n.editable)));
      await conflict();
      await sibling.reload();
      await sibling.waitForSelector("flutter-view",{state:"attached"});
      await loginSibling();
      await sibling.evaluate(id=>globalThis.findVeil(id),member);
      await conflict();
      await sibling.evaluate(()=>globalThis.events=[]);
      writeFileSync(process.env.PAIR_ID+".linkedFork","ok");
      await expectEvent(sibling,"chat:documents:[]");
      await sibling.evaluate(([peer,{id,version}])=>globalThis.sendVeil(peer,"note",
        JSON.stringify({id,version,body:"После отзыва"})),[member,draft]);
      await expectEvent(sibling,"chat:failed");
      await sibling.evaluate(()=>globalThis.events=[]);
      console.log("PASS linked note edit, reload and withdrawal");
    }
    if(process.env.PAIR_COLLECTIONS){
      const collection=async(kind,count,done=false)=> (await sibling.waitForFunction(([kind,count,done])=>{
        const event=globalThis.events.findLast(e=>e.startsWith("chat:documents:"));
        return event && JSON.parse(event.slice(15)).find(d=>d.kind===kind && d.editable &&
          !d.waiting && d.rows.length===count && (kind!=="taskList" || d.rows[0].completed===done));
      },[kind,count,done])).jsonValue();
      const edit=({id,version},change)=>sibling.evaluate(([peer,id,version,change])=>
        globalThis.sendVeil(peer,"note",JSON.stringify({id,version,body:JSON.stringify(change)})),
        [member,id,version,change]);
      writeFileSync(process.env.PAIR_ID+".collections","ok");
      const tasks=await collection("taskList",1);
      assert.equal(tasks.rows[0].title,"Отчёт");
      await edit(tasks,{id:tasks.rows[0].id,fields:{completed:true}});
      await collection("taskList",1,true);
      const event={title:"Встреча",notes:"",location:"Москва",start:1800000000000,end:1800003600000,allDay:false};
      const calendar=await collection("calendar",0);
      await edit(calendar,{fields:{...event,end:1}});
      await expectEvent(sibling,"chat:failed");
      await sibling.evaluate(()=>globalThis.events=[]);
      const calendarWorker=sibling.workers().find(w=>w.url().endsWith("/profile-worker.js"));
      if (process.env.XVEIL_TEST_FILE_LOSS) await calendarWorker.evaluate(async()=>{
        const {Probe}=await import("./protocol/veil.js");
        const send=Probe.prototype.send_direct, read=Probe.prototype.take_direct;
        const decode=data=>JSON.parse(new TextDecoder().decode(data));
        let receipt;
        globalThis.calendarAttempts=0;
        Probe.prototype.send_direct=function(peer,bytes,now) {
          const frame=decode(bytes);
          if(frame.t===28 || frame.t===29 && JSON.parse(frame.b).i===0) {
            const id=frame.t===28 ? frame.fid : "doca:"+JSON.parse(frame.b).tid;
            receipt??=id;
            if(id===receipt) globalThis.calendarAttempts++;
          }
          return send.call(this,peer,bytes,now);
        };
        Probe.prototype.take_direct=function(now){
          let data=read.call(this,now);
          while(data && receipt && globalThis.calendarAttempts===1) {
            const frame=decode(data);
            if(frame.t!==5 || frame.i!==receipt) break;
            globalThis.lostCalendarReceipt=true;
            data=read.call(this,now);
          }
          return data;
        };
      });
      await edit(calendar,{fields:event});
      const saved=await collection("calendar",1);
      assert.equal(saved.rows[0].title,event.title);
      if (process.env.XVEIL_TEST_FILE_LOSS) {
        assert.ok(await calendarWorker.evaluate(()=>globalThis.lostCalendarReceipt && globalThis.calendarAttempts>=2));
        console.log("Calendar edit retried with the same transfer ID and confirmed once");
      }
      await sibling.evaluate(()=>globalThis.events=[]);
      await edit(saved,{id:saved.rows[0].id,delete:true});
      await expectEvent(sibling,"chat:documents:[]");
      await sibling.evaluate(()=>globalThis.events=[]);
      console.log("PASS linked tasks, calendar validation, create, delete and withdrawal");
    }
    const visitor=await browser.newPage({ignoreHTTPSErrors:true});
    await visitor.goto(page.url());
    await visitor.waitForSelector("flutter-view",{state:"attached"});
    const visitorId=await seedProfile(visitor,"visitor-password");
    await visitor.evaluate(([host,pin,password])=>{
      globalThis.events=[];
      globalThis.loginVeil("wss://"+host+"/ws",pin,password,s=>{
        globalThis.events.push(s);
        if(s==="online") globalThis.publishVeil();
      },"","",()=>{});
    },[host,pin,"visitor-password"]);
    async function expectEvent(client,event) {
      try { await client.waitForFunction(e=>globalThis.events.includes(e),event,{timeout:10000}); }
      catch {throw Error("Expected "+event.slice(0,40)+"; got "+await client.evaluate(()=>globalThis.events.map(s=>s.slice(0,20))));}
    }
    await expectEvent(visitor,"published");
    for (const [client,other] of [[visitor,target],[sibling,visitorId]]) {
      await client.evaluate(t=>globalThis.findVeil(t),other);
      await expectEvent(client,"chat:available");
    }
    await visitor.evaluate(t=>globalThis.sendVeil(t,"request",""),target);
    await expectEvent(sibling,"chat:invite");
    await sibling.evaluate(t=>globalThis.sendVeil(t,"accept",""),visitorId);
    await expectEvent(visitor,"chat:ready");
    await visitor.evaluate(t=>globalThis.sendVeil(t,"message","Second device"),target);
    await sibling.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:lines:") &&
      JSON.parse(e.slice(11)).some(l=>!l.mine && l.b==="Second device")),null,{timeout:8000});
    console.log("New contact reached linked browser");
    // The receipt precedes both the signed device roster and a page reload.
    // The native copy must still arrive, without resending the direct text.
    await sibling.evaluate(t=>globalThis.sendVeil(t,"message","history from browser"),visitorId);
    await sibling.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("chat:lines:") &&
      JSON.parse(e.slice(11)).some(l=>l.mine && l.b==="history from browser" && l.delivered)),null,{timeout:10000});
    console.log("Linked browser received receipt");
    await sibling.reload();
    await sibling.waitForSelector("flutter-view",{state:"attached"});
    await loginSibling();
    await sibling.evaluate(t=>globalThis.findVeil(t),visitorId);
    await expectEvent(sibling,"chat:ready");
    writeFileSync(process.env.PAIR_ID+".sync",visitorId);
    const dropped=process.env.PAIR_ID+".dropped";
    for(let i=0;i<200 && !existsSync(dropped);i++) await sibling.waitForTimeout(100);
    assert.ok(existsSync(dropped),"the first linked copy never arrived");
    await expectEvent(sibling,"mirror-queue:1");
    await sibling.waitForFunction(id=>globalThis.events.some(e=>e.startsWith("mirrors:") &&
      JSON.parse(e.slice(8))[id]?.some(row=>row.b==="history from Mac")),visitorId,{timeout:20000});
    await sibling.reload();
    await sibling.waitForSelector("flutter-view",{state:"attached"});
    await loginSibling();
    await sibling.waitForFunction(id=>globalThis.events.some(e=>e.startsWith("mirrors:") &&
      JSON.parse(e.slice(8))[id]?.some(row=>row.b==="history from Mac")),visitorId,{timeout:20000});
    await sibling.evaluate(t=>globalThis.findVeil(t),visitorId);
    await expectEvent(sibling,"chat:ready");
    console.log("Linked browser received signed native history");
    const deviceDownload=sibling.waitForEvent("download",{timeout:40000});
    await sibling.evaluate(id=>{
      const row=JSON.parse(globalThis.events.filter(e=>e.startsWith("mirrors:")).at(-1).slice(8))[id]
        .find(m=>m.name==="linked-device.bin");
      if (!row?.cid) throw Error("missing linked reference");
      globalThis.sendVeil(id,"mirrorFile",row.cid);
    },visitorId);
    const deviceFile=await deviceDownload;
    assert.equal(deviceFile.suggestedFilename(),"linked-device.bin");
    assert.deepEqual(readFileSync(await deviceFile.path()),Buffer.from(Array.from({length:12719},(_,i)=>i%223)));
    console.log("PASS linked device file after reload");
    const picture=(size,modulus)=>{
      const bytes=Buffer.from(Array.from({length:size},(_,i)=>i%modulus));
      Buffer.from("R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==","base64").copy(bytes);
      return bytes;
    };
    const cloudDownload=sibling.waitForEvent("download",{timeout:30000});
    await sibling.evaluate(()=>{
      const index=JSON.parse(globalThis.events.filter(e=>e.startsWith("cloud:")).at(-1).slice(6));
      const file=index.find(r=>r.id==="personal");
      if(index.length!==3 || !file?.source || file.name!=="personal.bin" ||
        !index.some(r=>r.type==="folder" && r.name==="Документы" && r.id===file.parent))
        throw Error("missing personal cloud entry or stale deletion");
      globalThis.sendVeil("cloud:"+file.id,"mirrorFile",file.cid);
    });
    const cloudFile=await cloudDownload;
    assert.equal(cloudFile.suggestedFilename(),"personal.bin");
    assert.deepEqual(readFileSync(await cloudFile.path()),picture(8197,137));
    console.log("PASS signed personal cloud folder, deletion and download after reload");
    await sibling.evaluate(([id,data])=>globalThis.sendVeil(id,"file",
      JSON.stringify({name:"from-linked.bin",data})),
      [visitorId,Buffer.from(Array.from({length:13401},(_,i)=>i%227)).toString("base64")]);
    const returned=process.env.PAIR_ID+".returnedFile";
    for(let i=0;i<600 && !existsSync(returned);i++) await sibling.waitForTimeout(100);
    assert.ok(existsSync(returned),"missing linked browser file on native device");
    await sibling.waitForFunction(()=>{
      const counts=globalThis.events.filter(e=>e.startsWith("mirror-queue:"));
      return counts.includes("mirror-queue:1") && counts.at(-1)==="mirror-queue:0";
    },null,{timeout:30000});
    console.log("PASS linked mirror queue drained after reload");
    await sibling.evaluate(id=>globalThis.sendVeil(id,"cloudWrite",
      JSON.stringify({parent:"root-folder",name:"Из браузера",folder:true})),target);
    await expectEvent(sibling,"cloud-write:saved");
    const folder=await sibling.evaluate(()=>JSON.parse(globalThis.events.filter(e=>e.startsWith("cloud:")).at(-1).slice(6))
      .find(r=>r.type==="folder" && r.name==="Из браузера").id);
    const upload=picture(17313,219);
    await sibling.evaluate(([id,data,parent])=>globalThis.sendVeil(id,"cloudWrite",
      JSON.stringify({parent,name:"browser-cloud.bin",data})),[target,upload.toString("base64"),folder]);
    await sibling.waitForFunction(()=>globalThis.events.filter(e=>e==="cloud-write:saved").length===2);
    await sibling.waitForFunction(()=>globalThis.events.filter(e=>e.startsWith("mirror-queue:")).at(-1)==="mirror-queue:0",null,{timeout:30000});
    for(const [prior,name,parent,operation] of [
      ["browser-cloud.bin","renamed.gif",folder,"rename"],
      ["personal.bin","personal.bin",null,"move"],
      ["personal.bin","remote.gif",null,"rename"],
    ]){
      const count=await sibling.evaluate(([id,prior,name,parent,operation])=>{
        const events=globalThis.events;
        const replace=JSON.parse(events.findLast(e=>e.startsWith("cloud:")).slice(6)).find(r=>r.name===prior);
        const count=events.filter(e=>e==="cloud-write:saved").length;
        globalThis.sendVeil(id,"cloudWrite",JSON.stringify({folder:false,operation,replace,name,parent}));
        return count;
      },[target,prior,name,parent,operation]);
      await sibling.waitForFunction(n=>globalThis.events.filter(e=>e==="cloud-write:saved").length>n &&
        globalThis.events.findLast(e=>e.startsWith("mirror-queue:"))==="mirror-queue:0",count,{timeout:30000});
    }
    await sibling.reload();
    await sibling.waitForSelector("flutter-view",{state:"attached"});
    await loginSibling();
    await sibling.waitForFunction(parent=>globalThis.events.some(e=>e.startsWith("cloud:") &&
      JSON.parse(e.slice(6)).some(r=>r.name==="renamed.gif" && r.parent===parent)),folder,{timeout:20000});
    await sibling.evaluate(()=>globalThis.openVeilMedia("cloud"));
    const player=sibling.getByRole("dialog",{name:"Медиа облака"});
    await player.getByText("Фото",{exact:true}).click();
    assert.equal(await player.locator("nav button").count(),2);
    for(const name of ["renamed.gif","remote.gif"]){
      await player.getByRole("button",{name:new RegExp("^"+name)}).click();
      await sibling.waitForFunction(name=>{
        const img=document.querySelector("dialog.xv-library img");
        return img?.alt===name && img.naturalWidth===1 && img.src.startsWith("blob:");
      },name,{timeout:25000});
    }
    await player.getByRole("button",{name:"Закрыть"}).click();
    assert.equal(await player.count(),0);
    console.log("PASS linked cloud gallery decoded local and remote images after rename and reload");
    const savedCloud=sibling.waitForEvent("download",{timeout:15000});
    await sibling.evaluate(()=>{
      const row=JSON.parse(globalThis.events.filter(e=>e.startsWith("cloud:")).at(-1).slice(6))
        .find(r=>r.name==="renamed.gif");
      globalThis.sendVeil("cloud:"+row.id,"mirrorFile",row.cid);
    });
    assert.equal((await savedCloud).suggestedFilename(),"renamed.gif");
    assert.deepEqual(readFileSync(await (await savedCloud).path()),upload);
    const remote=sibling.waitForEvent("download",{timeout:30000});
    await sibling.evaluate(()=>{
      const row=JSON.parse(globalThis.events.findLast(e=>e.startsWith("cloud:")).slice(6)).find(r=>r.id==="personal");
      if (row.name!=="remote.gif" || row.parent!==null || row.revision!==1) throw Error("stale metadata");
      globalThis.sendVeil("cloud:"+row.id,"mirrorFile",row.cid);
    });
    assert.equal((await remote).suggestedFilename(),"remote.gif");
    assert.deepEqual(readFileSync(await (await remote).path()),picture(8197,137));
    console.log("PASS renamed local and remote cloud downloads across reload");
    writeFileSync(process.env.PAIR_ID+".cloudReady","ok");
    const stored=process.env.PAIR_ID+".cloudStored";
    for(let i=0;i<400 && !existsSync(stored);i++) await sibling.waitForTimeout(100);
    assert.ok(existsSync(stored),"missing browser cloud upload");
    console.log("PASS native fetch of encrypted browser cloud file after reload");
    await sibling.evaluate(([id,data])=>{
      const row=JSON.parse(globalThis.events.filter(e=>e.startsWith("cloud:")).at(-1).slice(6))
        .find(r=>r.name==="renamed.gif");
      globalThis.sendVeil(id,"cloudWrite",JSON.stringify({name:row.name,parent:row.parent,replace:row,data}));
    },[target,Buffer.alloc(129,17).toString("base64")]);
    await expectEvent(sibling,"cloud-write:saved");
    await sibling.waitForFunction(()=>globalThis.events.filter(e=>e.startsWith("mirror-queue:")).at(-1)==="mirror-queue:0",null,{timeout:30000});
    for(const operation of ["rename","move","delete"]){
      const writes=await sibling.evaluate(([id,folder,operation])=>{
        const events=globalThis.events;
        const count=events.filter(e=>e==="cloud-write:saved").length;
        const replace=JSON.parse(events.findLast(e=>e.startsWith("cloud:")).slice(6)).find(r=>r.id===folder);
        globalThis.sendVeil(id,"cloudWrite",JSON.stringify({folder:true,replace,operation,
          parent:operation==="move"?null:replace.parent,name:"Архив"}));
        return count;
      },[target,folder,operation]);
      await sibling.waitForFunction(count=>globalThis.events.filter(e=>e==="cloud-write:saved").length>count &&
        globalThis.events.findLast(e=>e.startsWith("mirror-queue:"))==="mirror-queue:0",writes,{timeout:30000});
    }
    const afterDelete=await sibling.evaluate(()=>JSON.parse(globalThis.events.findLast(e=>e.startsWith("cloud:")).slice(6)));
    assert.ok(!afterDelete.some(r=>r.id===folder));
    assert.equal(afterDelete.find(r=>r.name==="renamed.gif").parent,null);
    console.log("PASS linked cloud folder rename, move and non-recursive removal");
    const recycle=async(operation,name)=>{
      const count=await sibling.evaluate(([id,operation,name])=>{
        const events=globalThis.events;
        const replace=JSON.parse(events.findLast(e=>e.startsWith("cloud:")).slice(6)).find(r=>r.name===name);
        const count=events.filter(e=>e==="cloud-write:saved").length;
        if(!replace || (operation==="trash")!==(replace.type==="file")) throw Error("wrong trash state");
        globalThis.sendVeil(id,"cloudWrite",JSON.stringify({folder:false,operation,replace}));
        return count;
      },[target,operation,name]);
      if(operation==="purge") return expectEvent(sibling,"cloud-write:purged");
      try {
        await sibling.waitForFunction(n=>globalThis.events.filter(e=>e==="cloud-write:saved").length>n &&
          globalThis.events.findLast(e=>e.startsWith("mirror-queue:"))==="mirror-queue:0",count,{timeout:30000});
      } catch (error) {
        const status=await sibling.evaluate(()=>globalThis.events.filter(e=>
          /^(cloud-write:(saved|failed|locked)|mirror-queue:[0-9]+|retrying|online)$/.test(e)).slice(-10));
        throw Error(operation+" "+name+" "+status,{cause:error});
      }
    };
    if (process.env.XVEIL_TEST_FILE_LOSS) {
      const worker=sibling.workers().find(w=>w.url().endsWith("/profile-worker.js"));
      await worker.evaluate(()=>{globalThis.dropPull=true;});
      await sibling.evaluate(id=>{
        const replace=JSON.parse(globalThis.events.findLast(e=>e.startsWith("cloud:")).slice(6))
          .find(r=>r.type==="file" && r.name==="remote.gif");
        globalThis.sendVeil(id,"cloudWrite",JSON.stringify({folder:false,operation:"trash",replace}));
      },target);
      for(let i=0;i<100 && await worker.evaluate(()=>globalThis.dropPull);i++) await sibling.waitForTimeout(100);
      assert.equal(await worker.evaluate(()=>globalThis.dropPull),false);
      await sibling.reload();
      await sibling.waitForSelector("flutter-view",{state:"attached"});
      await loginSibling();
      await sibling.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("cloud:") &&
        JSON.parse(e.slice(6)).some(r=>r.name==="remote.gif" && r.type==="file")));
      assert.ok(await sibling.evaluate(()=>globalThis.events.findLast(e=>e.startsWith("mirror-queue:"))==="mirror-queue:0" &&
        !JSON.parse(globalThis.events.findLast(e=>e.startsWith("cloud:")).slice(6)).some(r=>r.type==="trash")));
      console.log("PASS interrupted remote trash request leaves original intact after reload");
    }
    await recycle("trash","renamed.gif");
    const lostManifest=process.env.XVEIL_TEST_FILE_LOSS &&
      sibling.workers().find(w=>w.url().endsWith("/profile-worker.js"));
    if (lostManifest) await lostManifest.evaluate(()=>{globalThis.dropPull=true;});
    await recycle("trash","remote.gif");
    if (lostManifest) {
      assert.equal(await lostManifest.evaluate(()=>globalThis.dropPull),false);
      console.log("PASS remote undo copy recovered after lost initial request");
    }
    await sibling.reload();
    await sibling.waitForSelector("flutter-view",{state:"attached"});
    await loginSibling();
    await sibling.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("cloud:") &&
      JSON.parse(e.slice(6)).filter(r=>r.type==="trash" && r.restorable).length===2));
    const savedTrash=sibling.waitForEvent("download");
    await sibling.evaluate(id=>{
      const row=JSON.parse(globalThis.events.findLast(e=>e.startsWith("cloud:")).slice(6))
        .find(r=>r.type==="trash" && r.name==="renamed.gif");
      globalThis.sendVeil(id,"trashDownload",JSON.stringify({...row,name:"untrusted.bin"}));
    },target);
    const copy=await savedTrash;
    assert.equal(copy.suggestedFilename(),"renamed.gif");
    assert.deepEqual(readFileSync(await copy.path()),Buffer.alloc(129,17));
    console.log("PASS verified local trash download without restoring or trusting UI filename");
    await recycle("restore","remote.gif");
    await recycle("purge","renamed.gif");
    const undo=sibling.waitForEvent("download");
    await sibling.evaluate(()=>{
      const rows=JSON.parse(globalThis.events.findLast(e=>e.startsWith("cloud:")).slice(6));
      const row=rows.find(r=>r.id==="personal");
      if(rows.some(r=>r.type==="trash" || r.name==="renamed.gif") || row.revision!==3)
        throw Error("invalid restore");
      globalThis.sendVeil("cloud:"+row.id,"mirrorFile",row.cid);
    });
    assert.equal((await undo).suggestedFilename(),"remote.gif");
    assert.deepEqual(readFileSync(await (await undo).path()),picture(8197,137));
    console.log("PASS local purge and remote file restore after browser reload");
    async function writeNote(text,previous) {
      await sibling.evaluate(([id,text,previous])=>{
        globalThis.events=globalThis.events.filter(e=>!e.startsWith("cloud-write:"));
        globalThis.sendVeil(id,"cloudWrite",JSON.stringify({
          name:"Запись",text,operation:"note",
          ...(previous?{replace:{id:previous.id},version:previous.version}:{})
        }));
      },[target,text,previous]);
    }
    const noteSaved=()=>sibling.waitForFunction(()=>globalThis.events.includes("cloud-write:saved") &&
      globalThis.events.findLast(e=>e.startsWith("mirror-queue:"))==="mirror-queue:0",null,{timeout:25000});
    async function readNote(name="Запись"){
      await sibling.evaluate(([id,name])=>{
        const row=JSON.parse(globalThis.events.findLast(e=>e.startsWith("cloud:")).slice(6))
          .find(r=>r.type==="note" && r.name===name);
        globalThis.events=globalThis.events.filter(e=>!e.startsWith("cloud-note:"));
        globalThis.sendVeil(id,"readNote",row.id);
      },[target,name]);
      await sibling.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("cloud-note:")));
      return sibling.evaluate(()=>JSON.parse(globalThis.events.findLast(e=>e.startsWith("cloud-note:")).slice(11)));
    }
    assert.deepEqual((await readNote("Текст")).texts,["Заметка с устройства"]);
    await writeNote("Первая строка");
    await noteSaved();
    const draft=await readNote();
    assert.deepEqual(draft.texts,["Первая строка"]);
    await writeNote("Новая строка 🌍",draft);
    await noteSaved();
    await writeNote("Старая версия",draft);
    await expectEvent(sibling,"cloud-write:failed");
    const noteStored=process.env.PAIR_ID+".noteStored";
    for(let i=0;i<400 && !existsSync(noteStored);i++) await sibling.waitForTimeout(100);
    assert.ok(existsSync(noteStored),"missing native note");
    await sibling.reload();
    await sibling.waitForSelector("flutter-view",{state:"attached"});
    await loginSibling();
    await sibling.waitForFunction(()=>globalThis.events.some(e=>e.startsWith("cloud:") &&
      JSON.parse(e.slice(6)).some(row=>row.type==="note")));
    assert.deepEqual((await readNote()).texts,["Новая строка 🌍"]);
    console.log("PASS signed personal note creation, edit, stale write refusal and reopen");
    await sibling.evaluate(t=>globalThis.findVeil(t),visitorId);
    await expectEvent(sibling,"chat:ready");
    const archive=Buffer.from(execFileSync("dart",["tool/history_fixture.dart",target,visitorId,"long","files"],
      {cwd:new URL("../",import.meta.url),encoding:"utf8"}),"base64");
    const picker=sibling.waitForEvent("filechooser");
    const imported=sibling.evaluate(async ([id,peer])=>{
      const result=await globalThis.readVeilHistory(id,peer,"history-password");
      if (result) globalThis.sendVeil(peer,"archive",result);
      return result;
    },[target,visitorId]);
    await (await picker).setFiles({name:"history.xv",mimeType:"application/octet-stream",buffer:archive});
    const rows=await imported;
    assert.equal(JSON.parse(rows).length,209);
    assert.equal(JSON.parse(rows)[205].file.name,"пример.bin");
    assert.equal(Buffer.from(JSON.parse(rows)[205].file.data,"base64").length,8193);
    assert.deepEqual(JSON.parse(rows)[0],{b:"visible",s:1,mine:false});
    await expectEvent(sibling,"chat:archive:"+rows);
    await sibling.evaluate(t=>globalThis.findVeil(t),visitorId);
    await sibling.waitForFunction(e=>globalThis.events.filter(v=>v===e).length===2,"chat:archive:"+rows);
    await sibling.reload();
    await sibling.waitForSelector("flutter-view",{state:"attached"});
    await loginSibling();
    await sibling.evaluate(t=>globalThis.findVeil(t),visitorId);
    await expectEvent(sibling,"chat:ready");
    await sibling.waitForFunction(e=>globalThis.events.includes(e),"chat:archive:"+rows);
    await sibling.evaluate(t=>globalThis.sendVeil(t,"archive","[]"),visitorId);
    await expectEvent(sibling,"chat:archive:[]");
    assert.ok(!await visitor.evaluate(()=>globalThis.events.some(e=>e.startsWith("chat:archive:"))));
    console.log("Linked browser reopened private archive alongside live messages");
    // Suspend the visitor's periodic refresh. Sending must still check
    // the recipient document before encrypting to a now-revoked device.
    const visitorWorker=visitor.workers().find(w=>w.url().endsWith("/profile-worker.js"));
    assert.ok(visitorWorker);
    await visitorWorker.evaluate(async()=>{
      const {Probe}=await import("./protocol/veil.js");
      const schedule=globalThis.setTimeout;
      const send=Probe.prototype.send_direct, lookup=Probe.prototype.find_contact;
      const checks = Probe.prototype.take_recipient_checks;
      Probe.prototype.take_recipient_checks=function(){
        const row = checks.call(this);
        if (row && !globalThis.firstRoster) globalThis.firstRoster = row;
        if (row && globalThis.replayRoster) {
          globalThis.replayRoster = false;
          return globalThis.firstRoster;
        }
        return row;
      };
      globalThis.lookups=0;
      Probe.prototype.find_contact=function(peer){
        globalThis.lookups++;
        return lookup.call(this,peer);
      };
      // Queue one committed text with no receipt. Release its pending retry
      // only after the sender has observed the new recipient document.
      Probe.prototype.send_direct=function(peer,bytes,now){
        if (JSON.parse(new TextDecoder().decode(bytes)).b==="Awaiting receipt") {
          globalThis.droppedAt=performance.now();
          return [];
        }
        return send.call(this,peer,bytes,now);
      };
      globalThis.setTimeout=(fn,ms,...args)=>{
        if (ms===500 && globalThis.droppedAt && !globalThis.heldRetry) {
          globalThis.heldRetry=()=>fn(...args);
          return -1;
        }
        return schedule(fn,ms===10000 ? 120000 : ms,...args);
      };
    });
    await visitor.evaluate(t=>{ globalThis.events=[]; globalThis.findVeil(t); },target);
    await expectEvent(visitor,"chat:ready");
    await visitor.evaluate(t=>globalThis.sendVeil(t,"message","Awaiting receipt"),target);
    await expectEvent(visitor,"chat:sent:Awaiting receipt");
    await visitor.evaluate(()=>{globalThis.events=[];});
    writeFileSync(process.env.PAIR_ID+".revoke","ok");
    try {
      await sibling.waitForFunction(()=>globalThis.events.includes("revoked"),null,{timeout:78000});
    } catch {throw Error("Revocation: "+await sibling.evaluate(()=>globalThis.events.map(e=>e.split(":")[0])));}
    assert.ok(!await visitor.evaluate(()=>globalThis.events.includes("lookup:changed")));
    await visitor.evaluate(t=>globalThis.sendVeil(t,"message","Blocked before encryption"),target);
    await visitor.waitForFunction(()=>globalThis.events.includes("lookup:changed"),null,{timeout:13000});
    assert.ok(!await visitor.evaluate(()=>globalThis.events.some(e=>e.startsWith("chat:sent:"))));
    await visitor.evaluate(t=>globalThis.sendVeil(t,"message","Must not send"),target);
    await expectEvent(visitor,"chat:failed");
    const lookups=await visitorWorker.evaluate(async()=>{
      await new Promise(resolve=>setTimeout(resolve,Math.max(0,5500-(performance.now()-globalThis.droppedAt))));
      globalThis.heldRetry();
      await new Promise(resolve=>setTimeout(resolve,750));
      return globalThis.lookups;
    });
    assert.equal(lookups,1,"a queued retry reopened the changed contact");
    // Replay the old verified roster at the WASM / vault boundary. A manual
    // lookup must stop before requesting the registry for the withdrawn key.
    assert.equal(await visitorWorker.evaluate(()=>{
      globalThis.replayRoster = true;
      return globalThis.firstRoster.split(":")[0];
    }),target);
    await visitor.evaluate(t=>{ globalThis.events=[]; globalThis.findVeil(t); },target);
    await expectEvent(visitor,"lookup:changed");
    assert.equal(await visitorWorker.evaluate(()=>globalThis.replayRoster),false);
    assert.ok(!await visitor.evaluate(()=>globalThis.events.includes("chat:ready")));
    console.log("Sender rejected a replayed pre-revocation roster during manual lookup");
    await visitor.evaluate(()=>globalThis.stopVeil());
    console.log("Browser observed signed native revocation and sender stopped using old recipient list");
    // A cold login must reject a known revoked key locally, even when
    // the next chosen route cannot report the revocation.
    await sibling.reload();
    await sibling.waitForSelector("flutter-view",{state:"attached"});
    async function offlineLogin(expected) {
      await sibling.evaluate(pin=>{
        globalThis.events=[];
        globalThis.loginVeil("wss://127.0.0.1:1/ws",pin,"linked-test-password",
          s=>globalThis.events.push(s),"","");
      },pin);
      await sibling.waitForFunction(()=>globalThis.events.length>0,null,{timeout:16000});
      assert.deepEqual(await sibling.evaluate(()=>globalThis.events),[expected]);
    }
    await offlineLogin("revoked");
    await sibling.evaluate(()=>new Promise((resolve,reject)=>{
      const req=indexedDB.open("xveil-browser-test-v1",1);
      req.onerror=()=>reject(req.error);
      req.onsuccess=()=>{
        const db=req.result;
        const tx=db.transaction("vault","readwrite");
        const store=tx.objectStore("vault");
        const marker=store.get("link-revoked.v1");
        marker.onsuccess=()=>{
          const bytes=marker.result;
          if (!(bytes instanceof Uint8Array) || bytes.length!==72) return tx.abort();
          bytes[0]^=1;
          store.put(bytes,"link-revoked.v1");
        };
        tx.oncomplete=()=>{ db.close(); resolve(); };
        tx.onabort=()=>{ db.close(); reject(Error("revocation marker")); };
      };
    }));
    await offlineLogin("storage");
    console.log("Cold login rejected the master-revoked browser key before contacting another node");
    await sibling.evaluate(()=>globalThis.stopVeil());
    await page.evaluate(()=>globalThis.stopVeil());
  }
  if (negative || process.env.VEIL_CLI_TEST) {
    const other = await browser.newPage({ignoreHTTPSErrors:true});
    await other.goto(page.url());
    await other.waitForSelector("flutter-view",{state:"attached"});
    const otherId = await seedProfile(other,"second-test-pass");
    assert.match(otherId,/^[a-f0-9]{64}$/);
    assert.notEqual(otherId,id);
    async function waitFor(client, event) {
      try {
        await client.waitForFunction(e => globalThis.dialog.includes(e), event, {timeout:firstPin && event==="online" ? 22000 : 12000});
      } catch {
        throw Error("Expected "+event+"; got "+await client.evaluate(()=>globalThis.dialog.map(s=>s.split(":")[0])));
      }
    }
    async function history(client, ...texts) {
      await client.waitForFunction(texts=>{
        const state = globalThis.dialog.findLast(s=>s.startsWith("chat:lines:"));
        if (!state) return false;
        const lines=JSON.parse(state.slice(11));
        return lines.length===texts.length && lines.every((l,i)=>l.b===texts[i] && (!l.mine || l.delivered));
      },texts,{timeout:8000});
    }
    const send=(client,target,action,body="")=>client.evaluate(
      args=>globalThis.sendVeil(...args),[target,action,body]);
    const texts=[];
    for (const resume of [false,true]) {
      for (const [client,password] of [[page,"sample-test-pass"],[other,"second-test-pass"]]) {
        if (resume) {
          await client.reload();
          await client.waitForSelector("flutter-view",{state:"attached"});
        }
        const discover = resume && client===page && !!process.env.VEIL_ROTATION;
        await client.evaluate(([host,pin,password,resume,discover])=>{
          globalThis.dialog=[];
          globalThis.loginVeil(discover ? "" : "wss://"+host+"/ws",pin,password,s=>{
            globalThis.dialog.push(s);
            if(!resume && s==="online") globalThis.publishVeil();
          },"testnet","",id=>globalThis.ownIdentity=id);
        },[host,discover && firstPin ? [firstPin,pin,backupPin].filter(Boolean).join("\n") : pin,password,resume,discover]);
        await waitFor(client,resume?"online":"published");
        if (discover && process.env.VEIL_CLI_TEST) {
          await waitFor(client,"seed:"+pin);
          assert.deepEqual(await client.evaluate(()=>globalThis.dialog.slice(0,3)),
            ["retrying:relays","retrying:empty","online"]);
          console.log("Login recovered after both unavailable relays and empty subscriptions");
        }
        assert.equal(await client.evaluate(()=>globalThis.ownIdentity),client===page?id:otherId);
      }
      for (const [client,target] of [[page,otherId],[other,id]]) {
        if (!resume && process.env.VEIL_CLI_TEST && client===other) continue;
        if (resume) await client.waitForFunction(t=>globalThis.dialog.some(
          s=>s.startsWith("peers:") && JSON.parse(s.slice(6)).includes(t)),target,{timeout:3000});
        await client.evaluate(t=>globalThis.findVeil(t),target);
        await waitFor(client,resume?"chat:ready":"chat:available");
        if(resume) await history(client,...texts);
      }
      if (!resume) {
        await send(page,otherId,"request");
        if (process.env.VEIL_CLI_TEST) {
          await waitFor(other,"pending:"+id);
          assert.equal(await other.evaluate(()=>globalThis.dialog.some(s=>s.startsWith("chat:"))),false);
          await other.evaluate(t=>globalThis.findVeil(t),id);
          await waitFor(other,"pending:");
        }
        await waitFor(other,"chat:invite");
        await send(other,id,"accept");
        await waitFor(page,"chat:ready");
        if(process.env.VEIL_CLI_TEST) await testCalls(page,other,otherId);
      }
      if (process.env.VEIL_CLI_TEST) {
        const document=async (client,text,kind)=> {
          const handle=await client.waitForFunction(([text,kind])=>{
            const e=globalThis.dialog.findLast(e=>e.startsWith("chat:documents:"));
            return e && JSON.parse(e.slice(15)).find(d=>!d.waiting && (kind!=="note" || d.text===text) && (d.kind??"note")===kind);
          },[text,kind],{timeout:15000}).catch(async error=>{
            for(const tab of [page,other]) console.log("document status",kind,await tab.evaluate(()=>
              globalThis.dialog.slice(-10).map(e=>e.startsWith("chat:documents:") ?
                JSON.parse(e.slice(15)).map(d=>[d.kind??"note",!!d.waiting]) : e.split(":")[0])));
            throw error;
          });
          return handle.jsonValue();
        };
        if(!resume){
          await send(page,otherId,"note",JSON.stringify({peer:otherId,create:{kind:"note",role:"editor"}}));
          const note=await document(other,"","note");
          assert.ok(note.editable);
          await document(page,"","note");
          await send(other,id,"note",JSON.stringify({id:note.id,version:note.version,body:"editor"}));
          const owner=await document(page,"editor","note");
          await document(other,"editor","note");
          await send(page,otherId,"note",JSON.stringify({id:owner.id,version:owner.version,body:"owner"}));
          // Intentionally submit the next invite before the edit receipt.
          for(const kind of ["calendar","taskList"]){
            await send(page,otherId,"note",JSON.stringify({peer:otherId,create:{kind,role:"viewer"}}));
            assert.equal(!!(await document(other,undefined,kind)).editable,false);
            await document(page,undefined,kind);
          }
        }
        for(const client of [other,page]){
          await document(client,"editor\nowner","note");
          for(const kind of ["calendar","taskList"])
            assert.equal(!!(await document(client,undefined,kind)).editable,client===page);
        }
        if(resume){
          const change=async (kind,access)=>{
            const old=await document(page,"editor\nowner",kind);
            await send(page,otherId,"note",JSON.stringify({id:old.id,version:old.version,access}));
            await page.waitForFunction(([id,access])=>{
              const e=globalThis.dialog.findLast(e=>e.startsWith("chat:documents:"));
              return e && JSON.parse(e.slice(15)).some(d=>d.id===id && d.access===access && !d.waiting);
            },[old.id,access],{timeout:15000});
          };
          await change("note","viewer");
          assert.ok(!(await document(other,"editor\nowner","note")).editable);
          await change("taskList","editor");
          assert.ok((await document(other,undefined,"taskList")).editable);
          await change("note","revoke");
          assert.ok(await other.evaluate(()=>!JSON.parse(globalThis.dialog.findLast(e=>e.startsWith("chat:documents:")).slice(15))
            .some(d=>!d.kind)));
          await change("note","editor");
          const restored=await document(other,"editor\nowner","note");
          assert.ok(restored.editable && restored.grant>1);
          await send(other,id,"note",JSON.stringify({id:restored.id,version:restored.version,body:"rejoined"}));
          for(const client of [other,page]) await document(client,"editor\nowner\nrejoined","note");
          console.log("Verified downgrade, upgrade, withdrawal and a new grant with a fresh edit");
        }
        console.log("Verified browser-owned shared note and viewer collections",resume?"after login":"on creation");
      }
      if (resume && process.env.VEIL_CLI_TEST) {
        if (process.env.VEIL_ROTATION) assert.deepEqual(seedAttempts,["silent","old"]);
        for (const client of [page,other]) {
          assert.equal(await client.evaluate(()=>globalThis.dialog.includes("published")),false);
        }
        await page.evaluate(()=>globalThis.publishVeil());
        await waitFor(page,"published");
        for (let round=0; round<(process.env.VEIL_ROTATION ? 2 : 1); round++) {
          for (const client of [page,other]) await client.evaluate(()=>{globalThis.dialog=[];});
          echoManualReconnect = round === 0 && !!firstPin;
          for (const socket of wss.clients) socket.terminate();
          for (const client of [page,other]) {
            await waitFor(client,"retrying");
            if (client===other && round===0 && firstPin) {
              await waitFor(client,"retrying:unverified");
              assert.equal(echoManualReconnect,false);
            }
            await waitFor(client,"chat:ready");
            await history(client,...texts);
          }
          await waitFor(page,"published");
          assert.equal(await other.evaluate(()=>globalThis.dialog.includes("published")),false);
        }
        if (process.env.VEIL_ROTATION) {
          assert.deepEqual(seedAttempts,["silent","old","silent","new","silent","new"]);
          if (backupPin) {
            for (const [from,to] of [["new","backup"],["backup","new"]]) {
              // Move the existing peer independently. The nodes are isolated
              // and cannot deliver a frame to a peer on the other node.
              await other.reload();
              await other.waitForSelector("flutter-view",{state:"attached"});
              await other.evaluate(([address,pin])=>{
                globalThis.dialog=[];
                globalThis.loginVeil("wss://"+address+"/ws",pin,"second-test-pass",s=>{
                  globalThis.dialog.push(s);
                  if (s==="online") globalThis.publishVeil();
                },"testnet","");
              },to==="backup" ? ["127.0.0.1:18089",backupPin] : [host,pin]);
              await waitFor(other,"published");
              await page.evaluate(()=>{globalThis.dialog=[];});
              const socket = [...wss.clients].find(ws=>ws.protocol===from);
              assert.ok(socket);
              if(to==="backup"){
                // Only suppress inbound data after publication. The socket
                // remains open and the active node still answers keepalives.
                mutedSocket=socket;
                suppressed=0;
                await page.waitForFunction(()=>globalThis.dialog.includes("retrying:interrupted"),null,{timeout:38000});
                assert.ok(suppressed>0);
                mutedSocket=undefined;
              } else {
                socket.terminate();
                await waitFor(page,"retrying");
              }
              await waitFor(page,"published");
              await waitFor(page,"seed:"+(to==="backup" ? backupPin : pin));
              assert.equal(seedAttempts.at(-1),to);
              await waitFor(page,"chat:ready");
              await other.evaluate(t=>globalThis.findVeil(t),id);
              await waitFor(other,"chat:ready");
              for (const [sender,target,body] of [[page,otherId,"Запрос"],[other,id,"Ответ"]]) {
                texts.push(body+" "+to);
                await send(sender,target,"message",texts.at(-1));
                await Promise.all([history(page,...texts),history(other,...texts)]);
              }
            }
            console.log("Verified mailbox readback and bidirectional delivery on a second independent node and return to the first");
          }
          console.log("Authenticated worker recovered from a silent, echoing and closed first seed, switched to the second seed’s newer signed tunnel and rejected stale replay");
        }
      }
      for(const [client,target,text] of [[page,otherId,"Первое"],[other,id,"Второе"]]){
        texts.push(resume ? text+" после перезапуска" : text);
        await send(client,target,"message",texts.at(-1));
        await Promise.all([history(page,...texts),history(other,...texts)]);
      }
      if (resume && process.env.VEIL_CLI_TEST) {
        const third = await browser.newPage({ignoreHTTPSErrors:true});
        await third.goto(page.url());
        await third.waitForSelector("flutter-view",{state:"attached"});
        const thirdId = await seedProfile(third,"third-test-pass");
        await third.evaluate(([host,pin,password,discover])=>{
          globalThis.dialog=[];
          globalThis.loginVeil(discover ? "" : "wss://"+host+"/ws",pin,password,s=>{
            globalThis.dialog.push(s);
            if (s==="online") globalThis.publishVeil();
          },"testnet","");
        },[host,pin,"third-test-pass",!!backupPin]);
        await waitFor(third,"published");
        if (backupPin) {
          assert.deepEqual(seedAttempts.slice(-3),["stale","replacement","replacement"]);
          assert.deepEqual(await third.evaluate(()=>globalThis.dialog.slice(0,3)),["retrying:silent","online","published"]);
          console.log("One pinned seed recovered from an invalid handshake through a newer signed address");
        }
        const select = (client,target)=>client.evaluate(id=>{
          globalThis.dialog=[];
          globalThis.findVeil(id);
        },target);
        await select(page,thirdId);
        await waitFor(page,"chat:available");
        await select(third,id);
        await waitFor(third,"chat:available");
        const requester=third.workers().find(w=>w.url().endsWith("/profile-worker.js"));
        await dropFirstAcceptance(requester);
        await send(third,id,"request");
        await waitFor(third,"chat:waiting");
        await waitFor(page,"chat:invite");
        await send(page,thirdId,"accept");
        await waitFor(third,"chat:ready");
        assert.ok(await requester.evaluate(()=>globalThis.sameRequest));
        await send(other,id,"message","Фоновое");
        await waitFor(page,"unread:"+otherId);
        await history(other,...texts,"Фоновое");
        await send(page,thirdId,"message","Активное");
        await history(page,"Активное");
        await history(third,"Активное");
        assert.ok(!await page.evaluate(()=>globalThis.dialog.some(s=>s.includes("Фоновое"))));
        await select(page,otherId);
        await history(page,...texts,"Фоновое");
        await send(third,id,"message","Ещё одно");
        await waitFor(page,"unread:"+thirdId);
        await history(third,"Активное","Ещё одно");
        await send(page,otherId,"message","Ответ");
        await history(other,...texts,"Фоновое","Ответ");
        await history(page,...texts,"Фоновое","Ответ");
        // Four independent eight-second timeouts must never look like a
        // damaged profile, even when total dial time exceeds thirty seconds.
        await page.evaluate(pin=>{
          globalThis.dialog=[];
          const urls=[1,2,3,4].map(n=>"wss://timeout-"+n+".example/ws").join("\n");
          globalThis.loginVeil(urls,pin,"sample-test-pass",s=>globalThis.dialog.push(s));
        },pin);
        await page.waitForFunction(()=>globalThis.dialog.includes("retrying:silent") || globalThis.dialog.includes("storage"),null,{timeout:42000});
        assert.deepEqual(await page.evaluate(()=>globalThis.dialog),["retrying:silent"]);
        assert.deepEqual(seedAttempts.slice(-4),Array(4).fill("manual-stall"));
        assert.ok(!seedAttempts.includes("unexpected-discovery"));
        console.log("Four stalled manual paths retained the unlocked profile and reported network failure");
        if (backupPin) {
          await page.evaluate(pin=>{
            globalThis.dialog=[];
            globalThis.loginVeil("wss://timeout-1.example/ws",pin,"sample-test-pass",
              s=>globalThis.dialog.push(s),"testnet","",undefined,true);
          },pin);
          await waitFor(page,"seed:"+pin);
          assert.deepEqual(seedAttempts.slice(-2),["manual-stall","new"]);
          assert.ok(!seedAttempts.includes("unexpected-discovery"));
          console.log("Explicit fallback recovered a stalled manual path through the same signed seed");
          // Destroy the login worker and page cache. Only the encrypted
          // vault survives. Suppress every relay response for this login.
          await page.reload();
          await page.waitForSelector("flutter-view",{state:"attached"});
          const previous = seedAttempts.length;
          await page.evaluate(pin=>{
            const post = Worker.prototype.postMessage;
            Worker.prototype.postMessage = function(data,...options) {
              if (data?.login) data.qaOfflineRelays = true;
              return post.call(this,data,...options);
            };
            globalThis.dialog=[];
            globalThis.loginVeil("",pin,"sample-test-pass",s=>globalThis.dialog.push(s),"testnet","");
          },pin);
          await waitFor(page,"online");
          assert.deepEqual(seedAttempts.slice(previous),["new"]);
          console.log("Cold login verified the rotated seed from the vault with all relays offline");
        }
        async function reopen() {
          await page.reload();
          await page.waitForSelector("flutter-view",{state:"attached"});
          await page.evaluate(([host,pin])=>{
            globalThis.dialog=[];
            globalThis.loginVeil("wss://manual-a.example/ws\nwss://manual-b.example/ws",pin,"sample-test-pass",s=>globalThis.dialog.push(s));
          },[host,pin]);
          await page.waitForFunction(()=>globalThis.dialog.some(e=>e.startsWith("peers:")),null,{timeout:15000});
        }
        await reopen();
        await waitFor(page,"unread:"+thirdId);
        assert.equal(await page.evaluate(()=>globalThis.dialog.filter(s=>s.startsWith("unread:")).length),1);
        await select(page,thirdId);
        await history(page,"Активное","Ещё одно");
        const previousSockets = new Set(wss.clients);
        await reopen();
        await waitFor(page,"route:manual-a.example");
        await select(page,thirdId);
        await history(page,"Активное","Ещё одно");
        assert.equal(await page.evaluate(()=>globalThis.dialog.some(s=>s.startsWith("unread:"))),false);
        const sender = [...wss.clients].filter(ws=>!previousSockets.has(ws));
        assert.equal(sender.length,1);
        await select(page,otherId);
        await waitFor(page,"chat:ready");
        assert.equal(sender[0].protocol,"manual-a");
        sender[0].removeAllListeners("message");
        const dropped = once(sender[0],"message");
        await send(page,otherId,"message","После обрыва");
        await waitFor(page,"chat:sent:После обрыва");
        await dropped;
        await select(page,thirdId);
        // Hold the normal backoff past the test deadline. The page must wake
        // its authenticated worker on network return, even after a quiet chat.
        const wakeWorker = page.workers().find(w=>w.url().endsWith("/profile-worker.js"));
        assert.ok(wakeWorker);
        await wakeWorker.evaluate(()=>{
          const schedule = globalThis.setTimeout;
          globalThis.setTimeout = (fn,ms,...args)=>{
            if (ms === 1000 && !globalThis.heldReconnect) {
              globalThis.heldReconnect = () => fn(...args);
              return schedule(fn,60000,...args);
            }
            return schedule(fn,ms,...args);
          };
        });
        sender[0].terminate();
        await waitFor(page,"retrying");
        assert.ok(await wakeWorker.evaluate(()=>!!globalThis.heldReconnect));
        const countBeforeWake = seedAttempts.length;
        await page.context().setOffline(true);
        await page.waitForFunction(()=>navigator.onLine === false);
        await page.context().setOffline(false);
        await waitFor(page,"route:manual-b.example");
        await page.evaluate(()=>dispatchEvent(new Event("online")));
        await wakeWorker.evaluate(()=>globalThis.heldReconnect());
        console.log("Browser network return woke the pending authenticated retry before its deadline");
        await waitFor(page,"chat:ready");
        await history(other,...texts,"Фоновое","Ответ","После обрыва");
        await history(page,"Активное","Ещё одно");
        assert.ok(!await page.evaluate(()=>globalThis.dialog.some(s=>s.includes("После обрыва"))));
        await select(page,otherId);
        await history(page,...texts,"Фоновое","Ответ","После обрыва");
        const live = [...wss.clients].filter(ws=>!previousSockets.has(ws));
        assert.equal(live.length,1);
        assert.equal(live[0].protocol,"manual-b");
        assert.deepEqual(seedAttempts.slice(countBeforeWake),["manual-b"]);
        live[0].removeAllListeners("message");
        await send(page,otherId,"message","Ручной повтор");
        await waitFor(page,"chat:sent:Ручной повтор");
        const original=await page.evaluate(()=>JSON.parse(globalThis.dialog.findLast(
          s=>s.startsWith("chat:lines:")).slice(11)).at(-1));
        assert.ok(!original.canRetry && !original.delivered);
        await reopen();
        await select(page,otherId);
        await page.waitForFunction(id=>globalThis.dialog.some(s=>s.startsWith("chat:lines:") &&
          JSON.parse(s.slice(11)).some(l=>l.i===id && l.canRetry)),original.i);
        await send(page,otherId,"resendText",original.i);
        for (const client of [other,page])
          await history(client,...texts,"Фоновое","Ответ","После обрыва","Ручной повтор");
        for (const client of [other,page]) assert.equal(await client.evaluate(()=>JSON.parse(
          globalThis.dialog.findLast(s=>s.startsWith("chat:lines:")).slice(11)).at(-1).i),original.i);
        await select(page,thirdId);
        await history(page,"Активное","Ещё одно");
        console.log("Lost text delivered once after reconnect with another chat open");
        // A quiet background chat has no outgoing retries to reopen it.
        await page.evaluate(()=>{globalThis.dialog=[];});
        const routeA=[...wss.clients].find(ws=>ws.protocol==="manual-a");
        assert.ok(routeA);
        routeA.terminate();
        await waitFor(page,"route:manual-b.example");
        await waitFor(page,"chat:ready");
        await send(other,id,"message","Пока открыт другой чат");
        await waitFor(page,"unread:"+otherId);
        await history(other,...texts,"Фоновое","Ответ","После обрыва","Ручной повтор","Пока открыт другой чат");
        await history(page,"Активное","Ещё одно");
        assert.ok(!await page.evaluate(()=>globalThis.dialog.some(s=>s.includes("Пока открыт другой чат"))));
        console.log("Quiet background chat resumed delivery without manual selection after WSS failover");
        await testMedia(page,third,id,thirdId,send,reopen,select);
        await third.evaluate(()=>globalThis.stopVeil());
        await third.close();
        console.log("Three profiles: background messages persisted and acknowledged in both chats");
      }
      for (const client of [page,other]) await client.evaluate(()=>globalThis.stopVeil());
    }
    // Only the second context has exactly one conversation. Inspect its raw
    // storage and corrupt the ciphertext before the next authenticated lookup.
    await other.evaluate(async peer=>{
      const db = await new Promise((resolve,reject)=>{
        const req=indexedDB.open("xveil-browser-test-v1");
        req.onsuccess=()=>resolve(req.result);
        req.onerror=reject;
      });
      const tx=db.transaction("vault","readwrite");
      const req=tx.objectStore("vault").openCursor();
      let changed=false;
      req.onsuccess=()=>{
        const c=req.result;
        if(!c) return;
        const data=c.value;
        const raw=c.key+new TextDecoder().decode(data);
        if(raw.includes(peer) || raw.includes("Первое")) return tx.abort();
        if(c.key.startsWith("chat.")){
          data[25]^=1;
          c.update(data);
          changed=true;
        }
        c.continue();
      };
      await new Promise((res,rej)=>{ tx.oncomplete=res; tx.onabort=rej; });
      db.close();
      if(!changed) throw Error("missing conversation");
    },id);
    await other.evaluate(([host,pin,id])=>{
      globalThis.dialog=[];
      globalThis.loginVeil("wss://"+host+"/ws",pin,"second-test-pass",s=>{
        globalThis.dialog.push(s);
        if(s==="online") globalThis.findVeil(id);
      });
    },[host,pin,id]);
    await waitFor(other,"storage");
    assert.equal(await other.evaluate(()=>globalThis.dialog.some(s=>s.startsWith("chat:"))),false);
    await other.close();
    if (negative) assert.equal(attempt,18);
    console.log("Two isolated browser identities exchanged messages through a loopback relay");
  }
  await page.context().setOffline(true);
  await page.reload();
  await page.waitForSelector("flutter-view", {
    state: "attached",
    timeout: 15000,
  });
  assert.equal(await profile(false), id);
  await page.evaluate(async () => {
    const db = await new Promise((resolve, reject) => {
      const req = indexedDB.open("xveil-browser-test-v1");
      req.onsuccess = () => resolve(req.result);
      req.onerror = reject;
    });
    await new Promise((resolve, reject) => {
      const tx = db.transaction("vault", "readwrite");
      const store = tx.objectStore("vault");
      const req = store.get("identity");
      req.onsuccess = () => {
        const bytes = req.result;
        bytes[bytes.length - 1] ^= 1;
        store.put(bytes, "identity");
      };
      tx.oncomplete = resolve;
      tx.onabort = reject;
    });
    db.close();
  });
  assert.equal(await profile(false), "invalid");
  assert.deepEqual(errors, []);
  console.log(
    "Chrome: Flutter WASM + protocol WASM + WSS passed",
    pin ? "native handshake + encrypted keepalive" : "split fixture",
  );
} finally {
  await browser.close();
  server?.close();
  site?.close();
  rmSync(dir, { recursive: true });
}
