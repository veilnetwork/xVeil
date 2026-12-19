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
  receive(16,chunk);
  receive(16,chunk);
  assert.deepEqual(events[1].mirrorFile,{name:"mirror.bin",bytes:data});
  assert.equal(events.length,2);
});
