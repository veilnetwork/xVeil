import test from "node:test";
import assert from "node:assert/strict";
import { deviceFiles } from "../src/device-files.js";
import { manifest } from "../src/content.js";

test("linked history accepts only requested bytes from the signed author while the reference survives",async()=>{
  const data=Uint8Array.of(7,8,9);
  const m=manifest("mirror.bin",data,"file",1);
  const peer="aa".repeat(32), source="bb".repeat(32), local="cc".repeat(32);
  const rows=[{source,cid:m.id}];
  const sent=[], events=[];
  const files=deviceFiles({messages:id=>id===peer?rows:[]},"dd".repeat(32),
    local,new Uint8Array(32),()=>new Uint8Array(64),
    (dst,frame)=>{
      assert.equal(Buffer.from(dst).toString("hex"),source);
      sent.push(frame);
      return true;
    },event=>events.push(event));
  function receive(t,body,from=source){
    files.receive(Buffer.concat([Buffer.from(from,"hex"),
      Buffer.from(JSON.stringify({v:2,t,b:JSON.stringify(body)}))]));
  }
  const chunk={cid:m.id,p:0,n:1,c:0,d:"BwgJ"};
  receive(40,m);
  assert.equal(files.request(source,m.id),false);
  assert.equal(files.request(peer,m.id),true);
  assert.equal(JSON.parse(sent[0].b).req,local);
  receive(40,m,peer);
  assert.equal(sent.length,1);
  receive(40,m);
  assert.equal(sent[1].t,15);
  receive(16,chunk,peer);
  assert.equal(events.length,0);
  rows.length=0;
  receive(16,chunk);
  await files.pump();
  assert.deepEqual(events,["chat:failed"]);
  rows.push({source,cid:m.id});
  assert.equal(files.request(peer,m.id),true);
  receive(40,m);
  receive(16,{...chunk,d:"BwgK"});
  assert.equal(events.length,1);
  const beforeRetry=sent.length;
  await files.pump();
  assert.equal(sent.length,beforeRetry+1);
  assert.equal(sent.at(-1).t,15);
  receive(16,chunk);
  receive(16,chunk);
  assert.deepEqual(events[1].mirrorFile,{name:"mirror.bin",bytes:data});
  assert.equal(events.length,2);
});

test("linked upload binds signature, device, file hash and live membership", async()=>{
  const {ed25519}=await import("@noble/curves/ed25519.js");
  const {blake3}=await import("@noble/hashes/blake3.js");
  const secret=new Uint8Array(32).fill(42);
  const pk=ed25519.getPublicKey(secret);
  const sender=Buffer.from(blake3(pk)).toString("hex");
  const gid="12".repeat(32), owner="34".repeat(32);
  const bytes=Uint8Array.of(7,8,9), name="from-linked.bin";
  const cid=manifest(name,bytes,"mid",1).id;
  let member=true, reads=0;
  const sent=[];
  const files=deviceFiles({canServe:id=>member && id===sender},gid,null,null,null,
    (dst,frame)=>{sent.push(frame);return true;},null,{
      owner,active:()=>true,
      readMirroredFile:async()=>{reads++;return {bytes,name,mid:"mid",mts:1};},
    });
  const ask={gid,cid,req:owner,n:"45".repeat(12),ts:Date.now()};
  const sig=ed25519.sign(Buffer.from(JSON.stringify(ask)),secret);
  const signed={...ask,apk:Buffer.from(pk).toString("base64"),sig:Buffer.from(sig).toString("base64")};
  function send(t,b,id=sender) {
    files.receive(Buffer.concat([Buffer.from(id,"hex"),
      Buffer.from(JSON.stringify({v:2,t,b:JSON.stringify(b)}))]));
  }
  send(15,{cid});
  send(26,signed,owner);
  send(26,{...signed,n:"55".repeat(12)});
  await files.pump();
  assert.equal(reads,0);
  send(26,signed);
  await files.pump();
  assert.equal(JSON.parse(sent[0].b).mid,undefined);
  send(26,signed);
  send(15,{cid},owner);
  send(15,{cid:gid});
  await files.pump();
  assert.equal(reads,1);
  assert.deepEqual(sent.map(e=>e.t),[40]);
  send(15,{cid});
  await files.pump();
  assert.equal(JSON.parse(sent[1].b).d,"BwgJ");
  send(15,{cid});
  member=false;
  await files.pump();
  assert.equal(sent.length,2);
  member=true;
  files.close();
  send(26,signed);
  await files.pump();
  assert.equal(files.active(),false);
  assert.equal(reads,1);
});

test("remote undo pull fails once on timeout or lost access and ignores late packets after close",async t=>{
  let time=0;
  t.mock.method(performance,"now",()=>time);
  const source="aa".repeat(32), peer="cloud:remote";
  const m=manifest("undo.bin",Uint8Array.of(7,8,9),"remote",1);
  let live=true;
  const results=[];
  const files=deviceFiles({messages:()=>live ? [{source,cid:m.id}] : []},
    "bb".repeat(32),"cc".repeat(32),new Uint8Array(32),()=>new Uint8Array(64),
    ()=>true,()=>assert.fail("private callback required"));
  const request=()=>assert.ok(files.request(peer,m.id,result=>results.push(result)));
  function receive(t,b) {
    files.receive(Buffer.concat([Buffer.from(source,"hex"),
      Buffer.from(JSON.stringify({v:2,t,b:JSON.stringify(b)}))]));
  }
  const chunk={cid:m.id,p:0,n:1,c:0,d:"BwgJ"};
  request();
  time+=20001;
  await files.pump();
  receive(40,m);
  assert.deepEqual(results,["chat:failed"]);
  request();
  receive(40,m);
  live=false;
  receive(16,chunk);
  await files.pump();
  assert.equal(files.active(),false);
  live=true;
  request();
  receive(40,m);
  files.close();
  receive(16,chunk);
  await files.pump();
  assert.deepEqual(results,["chat:failed","chat:failed"]);
  assert.equal(files.active(),false);
});

test("closing the viewer cancels only its own active pull and frees the next request",async()=>{
  const source="aa".repeat(32), peer="cloud:remote";
  const m=manifest("preview.gif",Uint8Array.of(7,8,9),"remote",1);
  const files=deviceFiles({messages:()=>[{source,cid:m.id}]},"bb".repeat(32),"cc".repeat(32),
    new Uint8Array(32),()=>new Uint8Array(64),()=>true,()=>assert.fail());
  function receive(t,b) {
    files.receive(Buffer.concat([Buffer.from(source,"hex"),
      Buffer.from(JSON.stringify({v:2,t,b:JSON.stringify(b)}))]));
  }
  assert.ok(files.request(peer,m.id,()=>assert.fail("cancelled preview"),"active"));
  receive(40,m);
  files.cancelPreview("stale");
  assert.ok(files.active());
  files.cancelPreview("active");
  assert.equal(files.active(),false);
  const chunk={cid:m.id,p:0,n:1,c:0,d:"BwgJ"};
  receive(16,chunk);
  let result;
  assert.ok(files.request(peer,m.id,r=>result=r));
  receive(40,m);
  files.cancelPreview("active");
  files.cancelPreview(undefined);
  receive(16,chunk);
  assert.deepEqual(result.mirrorFile.bytes,Uint8Array.of(7,8,9));
  assert.equal(files.active(),false);
});

test("linked pull retries a lost manifest within the original deadline and stops on withdrawal",async t=>{
  let elapsed=0;
  t.mock.method(performance,"now",()=>elapsed);
  const source="bb".repeat(32), cid="aa".repeat(32);
  const rows=[{source,cid}], sent=[], events=[];
  const files=deviceFiles({messages:()=>rows},"dd".repeat(32),"cc".repeat(32),
    new Uint8Array(32),()=>new Uint8Array(64),
    (dst,frame)=>{
      assert.equal(Buffer.from(dst).toString("hex"),source);
      sent.push(JSON.parse(frame.b).n);
      return true;
    },event=>events.push(event));
  assert.ok(files.request("cloud:file",cid));
  for (const ms of [3999,4000,4001,10000,15000,20001]) {
    elapsed=ms;
    await files.pump();
  }
  assert.equal(sent.length,3);
  assert.equal(new Set(sent).size,3);
  assert.deepEqual(events,["chat:failed"]);
  assert.ok(files.request("cloud:file",cid));
  rows.length=0;
  elapsed+=5000;
  await files.pump();
  assert.equal(sent.length,4);
  assert.deepEqual(events,["chat:failed","chat:failed"]);
});
