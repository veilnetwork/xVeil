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
