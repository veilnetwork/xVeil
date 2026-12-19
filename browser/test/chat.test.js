import test from "node:test";
import assert from "node:assert/strict";
import { conversation } from "../src/chat.js";

test("contact consent is bound to the peer and request, messages deduplicate", () => {
  const events = [], sent = [];
  const c = conversation("alice", (to, bytes) => {
    assert.equal(to,"alice");
    return sent.push(JSON.parse(new TextDecoder().decode(bytes)));
  }, s=>events.push(s));
  const receive = m=>c.receive(new TextEncoder().encode(JSON.stringify(m)));
  assert.equal(c.action("bob","request"),false);
  assert.equal(c.action("alice","message","early"),false);
  assert.ok(c.action("alice","request"));
  receive({t:1,b:"",cr:crypto.randomUUID()});
  const m = {t:2,b:"chat:ready",i:crypto.randomUUID()};
  receive(m);
  assert.deepEqual(events,["chat:waiting"]);
  receive({t:1,b:"",cr:sent[0].cr});
  assert.equal(receive(m),true);
  assert.equal(receive(m),false);
  assert.equal(c.action("alice","message","а".repeat(4096)),false);
  assert.ok(c.action("alice","message","hello"));
  assert.deepEqual(sent.slice(1).map(f=>f.t),[5,5,2]);
  assert.equal(sent[1].i,m.i);
  assert.deepEqual(events.map(e=>e.split(":")[1]),["waiting","ready","lines","sent","lines"]);
  receive({t:5,b:"",i:m.i});
  assert.equal(JSON.parse(c.snapshot()).lines[1].delivered,false);
  assert.equal(receive({t:5,b:"",i:sent[3].i}),false);
  const saved=JSON.parse(c.snapshot());
  assert.equal(saved.lines[1].delivered,true);
  const resumed=conversation("alice",()=>true,()=>{},saved);
  resumed.receive(new TextEncoder().encode(JSON.stringify(m)));
  assert.equal(JSON.parse(resumed.snapshot()).lines.length,2);
});

test("inbound invitation requires explicit acceptance and a successful send", () => {
  const events = [];
  let ok = false;
  const c = conversation("bob",()=>ok,s=>events.push(s));
  c.receive(Uint8Array.of(0xff));
  c.receive(new TextEncoder().encode(JSON.stringify({t:0,b:"",cr:crypto.randomUUID()})));
  assert.equal(c.action("bob","accept"),false);
  assert.deepEqual(events,["chat:invite"]);
  ok = true;
  assert.ok(c.action("bob","accept"));
  assert.deepEqual(events,["chat:invite","chat:ready"]);
});

test("receipt for a native handshake is bound to the admitted request",()=>{
  const sent=[];
  const c=conversation("peer",(_,bytes)=>sent.push(JSON.parse(new TextDecoder().decode(bytes))),()=>{});
  const receive=m=>c.receive(new TextEncoder().encode(JSON.stringify(m)));
  c.action("peer","request");
  const {cr}=sent[0], fid="accept:"+"a".repeat(64)+":"+crypto.randomUUID();
  receive({t:1,b:"",cr:crypto.randomUUID(),fid});
  receive({t:1,b:"",cr,fid:"request:"+cr});
  assert.equal(sent.length,1);
  receive({t:1,b:"",cr,fid});
  receive({t:1,b:"",cr,fid});
  assert.deepEqual(sent.slice(1),Array(2).fill({t:5,b:"",i:fid}));
  const incoming=conversation("peer",(_,bytes)=>sent.push(JSON.parse(new TextDecoder().decode(bytes))),()=>{});
  incoming.receive(new TextEncoder().encode(JSON.stringify(sent[0])));
  assert.deepEqual(sent.at(-1),{t:5,b:"",i:sent[0].fid});
});

test("reactions are per author, reversible and ordered across reloads", () => {
  const sent = [];
  const create = state => conversation("alice",(_,bytes)=>sent.push(JSON.parse(new TextDecoder().decode(bytes))),()=>{},state);
  const id = crypto.randomUUID();
  let c = create({accepted:true,lines:[{i:id,b:"message",mine:true}]});
  const react = emoji=>c.action("alice","react",JSON.stringify({id,emoji}));
  const receive = (b,s)=>c.receive(new TextEncoder().encode(JSON.stringify({
    t:23,i:id,b,s,fid:"rx:"+id+":"+crypto.randomUUID(),
  })));
  assert.equal(react("not an emoji"),false);
  assert.equal(react("👋👋"),false);
  assert.ok(react("👨‍👩‍👧"));
  assert.equal(sent[0].t,23);
  assert.equal(receive("🔥",10),true);
  assert.equal(sent.at(-1).t,5);
  assert.equal(receive("👍",9),false);
  assert.equal(receive("",11),true);
  c = create(JSON.parse(c.snapshot()));
  assert.equal(receive("🔥",10),false);
  const line = JSON.parse(c.snapshot()).lines[0];
  assert.equal(line.peerEmoji,"");
  assert.equal(line.ownEmoji,"👨‍👩‍👧");
  assert.ok(react(""));
  assert.ok(sent.at(-1).s > sent[0].s);
});

test("linked receipts wait for a roster across reopen without resending the direct text", () => {
  let scheduled=0;
  const open=saved=>conversation("peer",()=>true,()=>{},saved,{},null,null,null,
    {mirror:()=>scheduled++});
  const chat=open({accepted:true});
  chat.action("peer","message","sync once");
  const id=JSON.parse(chat.snapshot()).lines[0].i;
  const ack=new TextEncoder().encode(JSON.stringify({t:5,b:"",i:id}));
  assert.deepEqual(chat.pendingMirrors(),[]);
  chat.receive(ack);
  const resumed=open(JSON.parse(chat.snapshot()));
  resumed.receive(ack);
  assert.equal(scheduled,1);
  assert.deepEqual(resumed.pendingMirrors().map(l=>l.b),["sync once"]);
  delete resumed.pendingMirrors()[0].pendingMirror;
  const done=open(JSON.parse(resumed.snapshot()));
  done.receive(ack);
  assert.deepEqual(done.pendingMirrors(),[]);
  assert.equal(scheduled,1);
});

test("linked files survive reopen and are scoped to the original device and content",async()=>{
  for (const kind of ["file","offer"]) {
    const slots=new Map();
    const history={stageFile:(id,data)=>slots.set(id,data),readFile:id=>slots.get(id)};
    const open=saved=>conversation("peer",()=>true,()=>{},saved,history,null,null,null,
      {mirror:()=>{}});
    const chat=open({accepted:true});
    const bytes=Buffer.alloc(kind==="offer"?280017:17,5);
    assert.ok(chat.action("peer",kind,JSON.stringify({name:"a.bin",data:bytes.toString("base64")})));
    const id=JSON.parse(chat.snapshot()).lines[0].i;
    assert.deepEqual(chat.pendingMirrors(),[]);
    chat.receive(new TextEncoder().encode(JSON.stringify({t:5,b:"",i:id})));
    const resumed=open(JSON.parse(chat.snapshot()));
    const [line]=resumed.pendingMirrors();
    assert.equal(line.i,id);
    line.mirrorSource="device";
    line.mirrorCid=line.manifest?.id ?? "cid";
    delete line.pendingMirror;
    const saved=JSON.parse(resumed.snapshot());
    const done=open(saved);
    assert.ok(!done.mirroredFile("another",line.mirrorCid));
    assert.ok(!done.mirroredFile("device","wrong"));
    const copy=done.mirroredFile("device",line.mirrorCid);
    assert.deepEqual(Buffer.from((await done.preview(copy.i)).bytes),bytes);
    assert.deepEqual(done.pendingMirrors(),[]);
    saved.lines[0].expired=true;
    assert.ok(!open(saved).mirroredFile("device",line.mirrorCid));
  }
});
