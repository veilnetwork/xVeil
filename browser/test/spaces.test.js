import test from "node:test";
import assert from "node:assert/strict";
import { createHash, generateKeyPairSync, sign } from "node:crypto";
import { extendChannel, groupFrames, snapshots, spaceRoot } from "../src/spaces.js";

const owner="1".repeat(64),gid="2".repeat(64),me="3".repeat(64);
const {privateKey,publicKey}=generateKeyPairSync("ed25519");
const key=publicKey.export({format:"der",type:"spki"}).subarray(-32);
const m={v:3,kind:"xveil.space",gid,owner,gpk:key.toString("base64"),name:"Первый",ts:1,alg:"ed25519",desc:"🌍".repeat(970),visibility:"private",discoverable:false};
m.msig=sign(null,Buffer.from(JSON.stringify(m)),privateKey).toString("base64");

test("Space manifests bind canonical fields, active device and direct contact",()=>{
  const check=(id,k)=>id===owner && key.equals(k);
  assert.deepEqual(spaceRoot(m,owner,check),m);
  assert.equal(spaceRoot(m,me,check),undefined);
  assert.equal(spaceRoot(m,owner,()=>false),undefined);
  for(const field of [{name:"other"},{desc:"edited"},{v:1},{msig:"A".repeat(88)},{extra:1}]){
    assert.equal(spaceRoot({...m,...field},owner,check),undefined);
  }
});

test("snapshot digest, destination and chunk metadata bind reassembly",()=>{
  const bundle={m,c:[],g:[]};
  const b=Buffer.from(JSON.stringify(bundle));
  const digest=createHash("sha256").update("xveil.replication.group-snapshot.v1\0"+gid+"\0").update(b).digest("hex");
  const tid="grp:"+gid+":"+digest+":"+me;
  const n=Math.ceil(b.length/1800);
  const chunk=(i,change={})=>({t:25,fid:"grpc:"+tid+":"+i,b:JSON.stringify({
    i,n,tid,a:1,d:b.subarray(i*1800,(i+1)*1800).toString("base64"),...change})});
  const read=snapshots(me);
  const other=snapshots(owner);
  for(let i=n-1;i>=0;i--) assert.equal(other(chunk(i)),undefined);
  assert.equal(read(chunk(0,{n:999})),undefined);
  assert.equal(read({...chunk(0),fid:"grpc:"+tid+":1"}),undefined);
  assert.equal(read(chunk(0)),undefined);
  assert.equal(read(chunk(0,{d:"A".repeat(2400)})),undefined);
  for(let i=n-1;i>0;i--) assert.equal(read(chunk(i)),undefined);
  assert.deepEqual(read(chunk(0)),bundle);
  assert.equal(read(chunk(0,{d:"A".repeat(2400)})),undefined);
  for(let i=1;i<n;i++) assert.equal(read(chunk(i)),undefined);
});

test("outbound community frames round trip across UTF-8 boundaries",()=>{
  for(const desc of ["short","🌍".repeat(2200)]){
    const bundle={m:{...m,desc},c:[],g:[{author:me}],docs:{[me]:"abc"}};
    const frames=groupFrames(bundle,owner);
    const read=snapshots(owner);
    assert.equal(frames[0].t,desc==="short"?24:25);
    for(const frame of frames.slice(1).reverse()) assert.equal(read(frame),undefined);
    assert.deepEqual(read(frames[0]),bundle);
  }
});

test("compact channel updates require the exact manifest, author and contiguous rows",()=>{
  const row=seq=>({author:owner,gid,seq,v:2,sig:"s"+seq});
  const held={m,ke:[{}],c:[{}],g:[row(0)]};
  const mh=createHash("sha256").update(JSON.stringify(m)).digest("hex").slice(0,32);
  const delta={mid:gid,mh,c:[],g:[row(1)]};
  const read=snapshots(me);
  const bundle=read(groupFrames(delta,me)[0]);
  assert.deepEqual(bundle,delta);
  const merged=extendChannel(held,bundle);
  const other={...row(0),author:me};
  assert.deepEqual(extendChannel(held,{...delta,g:[other,row(1)]}).g,[row(0),other,row(1)]);
  assert.deepEqual(merged.g,[row(0),row(1)]);
  assert.deepEqual(extendChannel(held,{m,c:[],g:[row(1)]}),merged);
  assert.equal(extendChannel(held,{m:{...m,name:"fake"},c:[],g:[row(1)]}),undefined);
  assert.deepEqual(extendChannel(merged,delta),merged);
  assert.deepEqual(held.g,[row(0)]);
  for(const field of [{mid:owner},{mh:"0".repeat(32)},{c:[{}]},{g:[row(2)]},
      {g:[{...row(1),author:me}]},{g:[{...row(0),sig:"other"}]}]){
    assert.equal(extendChannel(held,{...delta,...field}),undefined);
  }
  assert.equal(extendChannel(undefined,delta),undefined);
  assert.equal(read(groupFrames({...delta,m},me)[0]),undefined);
});

test("native note envelopes are scoped to document digest, recipient and kind",()=>{
  const bundle={v:2,kind:"invite",root:{did:gid},controls:[],operations:[]};
  const b=JSON.stringify(bundle);
  const sum=(id,domain="cloud-document")=>createHash("sha256")
    .update("xveil.replication."+domain+".v1\0"+id+"\0"+b).digest("hex");
  const frame={t:28,fid:"doc:"+gid+":"+sum(gid)+":"+me,b};
  const read=snapshots(me,{cloud:true});
  assert.deepEqual(read(frame),bundle);
  assert.equal(snapshots(me)(frame),undefined);
  assert.equal(snapshots(owner,{cloud:true})(frame),undefined);
  assert.equal(read({...frame,t:24}),undefined);
  assert.equal(read({...frame,b:b+" "}),undefined);
  assert.equal(read({...frame,fid:"doc:"+owner+":"+sum(owner)+":"+me}),undefined);
  assert.equal(read({...frame,fid:"doc:"+gid+":"+sum(gid,"group-snapshot")+":"+me}),undefined);
});

test("revoked notes release ciphertext and reject replay until an extending grant",async t=>{
  const {conversation}=await import("../src/chat.js");
  const events=[];
  const dialog=saved=>conversation(owner,()=>true,e=>events.push(e),saved,{},me);
  globalThis.xveilCloud=async data=>JSON.stringify(JSON.parse(data).frame.verified);
  t.after(()=>delete globalThis.xveilCloud);
  const event=(log,revoked=false,pad=0)=>{
    const b=JSON.stringify({v:2,kind:revoked?"snapshot":"invite",root:{did:gid},
      verified:{id:gid,root:"original",log,ops:[],revoked,text:revoked?null:"shared"},
      payload:"A".repeat(pad)});
    const digest=createHash("sha256").update("xveil.replication.cloud-document.v1\0"+gid+"\0"+b).digest("hex");
    return Buffer.from(JSON.stringify({t:28,fid:"doc:"+gid+":"+digest+":"+me,b}));
  };
  const chat=dialog({accepted:true});
  assert.ok(await chat.receive(event(["grant"])));
  assert.ok(await chat.receive(event(["grant","revoke"],true,900)));
  assert.equal(events.at(-1),"chat:documents:[]");
  assert.doesNotMatch(chat.snapshot(),/payload|shared/);
  const reopened=dialog(JSON.parse(chat.snapshot()));
  await reopened.present();
  assert.equal(events.at(-1),"chat:documents:[]");
  assert.equal(await reopened.receive(event(["grant"])),false);
  assert.equal(await reopened.receive(event(["grant","fork","new"])),false);
  assert.ok(await reopened.receive(event(["grant","revoke","new"])));
  assert.match(events.at(-1),/shared/);
});

test("owner edits are monotonic, re-grants require a fresh offer and a full cache withholds ACK",async t=>{
  const {conversation}=await import("../src/chat.js");
  const events=[],acks=[];
  const dialog=saved=>conversation(owner,(_,data)=>acks.push(JSON.parse(new TextDecoder().decode(data))),
    e=>events.push(e),saved,{},me);
  globalThis.xveilCloud=async data=>JSON.stringify(JSON.parse(data).frame.verified);
  t.after(()=>delete globalThis.xveilCloud);
  function frame(kind,ops,grant=1,id=gid){
    const log=grant===1?["allow"]:["allow","remove","restore"];
    const b=JSON.stringify({v:2,kind,root:{did:id},verified:{id,root:"same",ops,log,grant,text:ops.join(" ")}});
    const digest=createHash("sha256").update("xveil.replication.cloud-document.v1\0"+id+"\0"+b).digest("hex");
    return Buffer.from(JSON.stringify({t:28,fid:"doc:"+id+":"+digest+":"+me,b}));
  }
  const chat=dialog({accepted:true});
  assert.equal(await chat.receive(frame("delta",["v1","v2"])),false);
  assert.equal(events.at(-1),"chat:documents:[]");
  assert.equal(acks.length,1);
  const resumed=dialog(JSON.parse(chat.snapshot()));
  await resumed.present();
  assert.equal(events.at(-1),"chat:documents:[]");
  assert.ok(await resumed.receive(frame("invite",["v1"])));
  assert.match(events.at(-1),/v1 v2/);
  assert.equal(await resumed.receive(frame("delta",["v1","fork"])),false);
  assert.equal(acks.length,2);
  assert.ok(await resumed.receive(frame("delta",["v1","v2","v3"])));
  assert.match(events.at(-1),/v1 v2 v3/);
  assert.equal(await resumed.receive(frame("delta",["v1","v2","v3"])),false);
  assert.equal(acks.length,4);
  assert.ok(await resumed.receive(frame("delta",["v1","v2","v3","v4"],3)));
  assert.equal(events.at(-1),"chat:documents:[]");
  assert.equal(await resumed.receive(frame("invite",["v1"])),false);
  assert.equal(events.at(-1),"chat:documents:[]");
  assert.equal(acks.length,5);
  assert.ok(await resumed.receive(frame("invite",["v1","v2","v3","v4"],3)));
  assert.match(events.at(-1),/v4/);
  for(const id of "456789a") assert.ok(await resumed.receive(frame("invite",["a"],1,id.repeat(64))));
  assert.equal(await resumed.receive(frame("invite",["a"],1,"b".repeat(64))),false);
  assert.equal(acks.length,13);
});

test("only an editor can append and retry reuses the saved encrypted delta",async t=>{
  const {conversation}=await import("../src/chat.js");
  const events=[];
  let proof=1;
  const dialog=saved=>conversation(owner,()=>true,e=>events.push(e),saved,{},me,null,null,
    {canWrite:true,document:()=>new Uint8Array([proof,2,3])});
  let signatures=0;
  globalThis.xveilCloud=async data=>{
    const {frame,draft}=JSON.parse(data);
    if(!draft) return JSON.stringify(frame.verified);
    signatures++;
    return JSON.stringify({delta:{...frame,kind:"delta",ciphertext:"x".repeat(2300),
      verified:{...frame.verified,ops:["base","edit"]}}});
  };
  t.after(()=>delete globalThis.xveilCloud);
  const grant=(editable,revoked=false)=>({v:2,kind:revoked?"snapshot":"invite",root:{did:gid},
    verified:{id:gid,root:"same",ops:["base"],log:revoked?["allow","remove"]:["allow"],
      editable,revoked,text:"visible"}});
  const wire=frame=>Buffer.from(JSON.stringify(groupFrames(frame,me,true)[0]));
  const draft=JSON.stringify({id:gid,body:"private draft",
    version:createHash("sha256").update(JSON.stringify(["same",["allow"],["base"]])).digest("hex")});
  const reader=dialog({accepted:true});
  await reader.receive(wire(grant(false)));
  assert.equal(await reader.appendNote(draft),false);
  assert.equal(signatures,0);
  const editor=dialog({accepted:true});
  await editor.receive(wire(grant(true)));
  const sent=await editor.appendNote(draft);
  assert.equal(sent[0].packets.length,2);
  assert.doesNotMatch(editor.snapshot(),/private draft/);
  const assemble=snapshots(owner,{cloud:true});
  const update=sent[0].packets.map(bytes=>assemble(JSON.parse(new TextDecoder().decode(bytes)))).at(-1);
  assert.equal(update.editorDocument,"AQID");
  proof=4;
  const restored=dialog(JSON.parse(editor.snapshot()));
  await restored.present();
  assert.match(events.at(-1),/waiting/);
  assert.equal(await restored.appendNote(draft),false);
  const receipt="doca:"+JSON.parse(JSON.parse(new TextDecoder().decode(sent[0].packets[0])).b).tid;
  assert.equal(sent[0].receipt,receipt);
  assert.ok(restored.pendingDelivery(receipt));
  assert.equal(await restored.retryDocument(receipt+"x"),false);
  assert.deepEqual(await restored.retryDocument(receipt),sent[0].packets);
  assert.deepEqual(await restored.appendNote(JSON.stringify({id:gid,retry:true})),sent);
  assert.equal(signatures,1);
  await restored.receive(wire(grant(false,true)));
  assert.equal(events.at(-1),"chat:documents:[]");
  assert.ok(!restored.pendingDelivery(receipt));
  assert.equal(await restored.retryDocument(receipt),false);
  assert.equal(await restored.appendNote(JSON.stringify({id:gid,retry:true})),false);
});

test("concurrent owner delta preserves exact pending editor transfer across reopen",async t=>{
  const {sharedNotes}=await import("../src/notes.js");
  const docs=[],acks=[],events=[];
  const dialog=saved=>sharedNotes(saved,owner,me,null,null,w=>acks.push(w),e=>events.push(e),
    {canWrite:true,document:()=>new Uint8Array([42])});
  const rows=ids=>ids.map(id=>({id}));
  const frame=ids=>({v:2,kind:"delta",root:{did:gid},controls:[1],operations:rows(ids),
    envelopes:[1],payloads:rows(ids)});
  globalThis.xveilCloud=async data=>{
    const {frame:f,draft}=JSON.parse(data);
    if(draft) return JSON.stringify({delta:frame(["base","mine"])});
    const ops=f.operations.map(r=>r.id);
    if(!ops.includes("base") || ops.includes("bad")) return "";
    return JSON.stringify({id:gid,root:"root",log:["grant"],ops,text:ops.join(" "),editable:true});
  };
  t.after(()=>delete globalThis.xveilCloud);
  const wire=f=>groupFrames(f,me,true)[0];
  const editor=dialog(docs);
  await editor.receive(wire({...frame(["base"]),kind:"invite"}));
  const version=JSON.parse(events.at(-1).slice(15))[0].version;
  const sent=await editor.append(JSON.stringify({id:gid,body:"edit",version}));
  assert.ok(sent);
  assert.ok(await editor.receive(wire(frame(["base","other"]))));
  assert.ok(await editor.receive(wire({...frame(["later"]),controls:[],envelopes:[]})));
  assert.equal(await editor.receive(wire(frame(["bad"]))),false);
  assert.equal(await editor.receive(wire({...frame(["extra"]),operations:[{id:"mine",changed:true}]})),false);
  assert.equal(await editor.receive(wire({...frame(["extra"]),controls:[2]})),false);
  assert.equal(await editor.receive(wire({...frame(["extra"]),envelopes:[2]})),false);
  assert.equal(await editor.receive(wire(frame(["extra","extra"]))),false);
  assert.equal(await editor.receive(wire({...frame(["extra"]),unknown:true})),false);
  assert.equal(acks.length,3);
  const restored=dialog(structuredClone(docs));
  await restored.present();
  assert.match(events.at(-1),/base mine other later/);
  assert.deepEqual(await restored.append(JSON.stringify({id:gid,retry:true})),sent);
  assert.ok(restored.confirm(docs[0].out));
  assert.doesNotMatch(events.at(-1),/waiting/);
});

test("linked note reader requires a live sibling grant and a valid signature",async t=>{
  const {readNote}=await import("../src/spaces.js");
  const payload=Buffer.from("note edit");
  const signature=sign(null,payload,privateKey);
  let live=false;
  const signer={pk:new Uint8Array(32),sibling:pk=>live && key.equals(pk)};
  globalThis.xveilCloud=async ()=>globalThis.xveilVerifyOwn(key,payload,signature) ? '{"ok":true}' : "";
  t.after(()=>delete globalThis.xveilCloud);
  const read=()=>readNote({editorDocument:"untrusted"},owner,me,()=>true,null,signer);
  assert.equal(await read(),undefined);
  live=true;
  assert.ok((await read()).ok);
  signature[0]^=1;
  assert.equal(await read(),undefined);
  signature[0]^=1;
  live=false;
  assert.equal(await read(),undefined);
});

test("linked editor pins the displayed version and never signs over a sibling fork",async t=>{
  const {sharedNotes}=await import("../src/notes.js");
  const docs=[],events=[],acks=[];
  const dialog=saved=>sharedNotes(saved,owner,me,null,null,w=>acks.push(w),e=>events.push(e),
    {canWrite:false,canWriteNote:true,document:()=>new Uint8Array([42])});
  const frame=(ops,kind="snapshot")=>({v:2,kind,root:{did:gid},controls:[1],operations:ops,
    envelopes:[1],payloads:ops.map(o=>({id:o.id}))});
  const mine={id:"mine",author:me,apk:"device1",seq:0};
  const sibling={...mine,id:"other",apk:"device2"};
  let signatures=0;
  globalThis.xveilCloud=async data=>{
    const {frame:f,draft}=JSON.parse(data);
    if(f.invalid) return "";
    if(draft){
      signatures++;
      return JSON.stringify({delta:frame([...f.operations,mine],"delta")});
    }
    const ops=f.operations.map(o=>o.id);
    return JSON.stringify({id:gid,root:"root",log:f.withdrawn ? ["grant","revoke"] : ["grant"],
      revoked:!!f.withdrawn,ops,text:ops.join(" "),editable:true});
  };
  t.after(()=>delete globalThis.xveilCloud);
  const wire=f=>groupFrames(f,me,true)[0];
  const editor=dialog(docs);
  const view=()=>JSON.parse(events.at(-1).slice(15))[0];
  const append=version=>editor.append(JSON.stringify({id:gid,body:"edit",version}));
  await editor.receive(wire(frame([],"invite")));
  const stale=view().version;
  assert.equal(view().editable,true);
  const base={id:"base",author:owner};
  await editor.receive(wire(frame([base])));
  assert.equal(await append(stale),false);
  assert.equal(await append(undefined),false);
  assert.equal(signatures,0);
  assert.ok(await append(view().version));
  assert.equal(signatures,1);
  assert.equal(await editor.receive(wire({...frame([base,sibling]),invalid:true})),false);
  assert.equal(view().waiting,true);
  assert.equal(await editor.receive(wire(frame([base,sibling]))),true);
  assert.equal(acks.length,2);
  assert.equal(view().conflict,true);
  assert.equal(view().text,"base mine");
  assert.equal(view().editable,undefined);
  assert.equal(await append(view().version),false);
  const reopened=dialog(structuredClone(docs));
  await reopened.present();
  assert.equal(view().conflict,true);
  assert.equal(await reopened.append(JSON.stringify({id:gid,retry:true})),false);
  await reopened.receive(wire({...frame([base,sibling]),withdrawn:true}));
  assert.equal(view(),undefined);
  assert.equal(signatures,1);
});

test("shared collections borrow spare attachment capacity but never evict held bytes",async t=>{
  const {conversation}=await import("../src/chat.js");
  globalThis.xveilCloud=async data=>{
    const {frame:f}=JSON.parse(data);
    return JSON.stringify({id:f.root.did,root:f.root.did,kind:f.root.kind,
      rows:[],log:["grant"],ops:[]});
  };
  t.after(()=>delete globalThis.xveilCloud);
  const acks=[],events=[];
  const dialog=saved=>conversation(owner,(_,data)=>acks.push(data),e=>events.push(e),saved,{},me);
  const offer=async(chat,kind,id,size)=>{
    const wire=groupFrames({v:2,kind:"invite",root:{did:id,kind},payload:"A".repeat(size)},me,true);
    let accepted=false;
    for(const frame of wire) accepted=await chat.receive(Buffer.from(JSON.stringify(frame)));
    return accepted;
  };
  const chat=dialog({accepted:true});
  assert.ok(await offer(chat,"taskList",gid,34000));
  assert.ok(await offer(chat,"calendar","4".repeat(64),52000));
  const resumed=dialog(JSON.parse(chat.snapshot()));
  await resumed.present();
  assert.deepEqual(JSON.parse(events.at(-1).slice(15)).map(d=>d.kind),["taskList","calendar"]);
  const full=dialog({accepted:true,lines:[{data:"D".repeat(480000)}]});
  assert.ok(await offer(full,"taskList",gid,34000));
  const before=full.snapshot(), count=acks.length;
  assert.equal(await offer(full,"calendar","4".repeat(64),34000),false);
  assert.equal(full.snapshot(),before);
  assert.equal(acks.length,count);
});

test("owner access change is bound to the local journal and retries use the same public frame",async t=>{
  const {sharedNotes}=await import("../src/notes.js");
  const docs=[],events=[];
  const dialog=(saved,canWrite=true)=>sharedNotes(saved,owner,me,()=>true,null,()=>{},
    e=>events.push(e),{canWrite,document:()=>new Uint8Array([9]),localDocument:()=>new Uint8Array(101)});
  const view=()=>JSON.parse(events.at(-1).slice(15))[0];
  const base={v:2,kind:"invite",root:{did:gid},controls:[],operations:[],payloads:[],envelopes:[]};
  let changes=0;
  globalThis.xveilCloud=async data=>{
    const {create,frame,access,owned}=JSON.parse(data);
    if(create) return JSON.stringify({frame:base,local:"local-key-one"});
    if(access){
      changes++;
      return JSON.stringify({frame:{...base,kind:"snapshot",controls:[...frame.controls,access]},local:"local-key-two"});
    }
    return JSON.stringify({id:gid,root:"root",log:frame.controls,ops:[],editable:true,
      text:"value",access:owned?(frame.controls.at(-1)??"editor"):undefined});
  };
  t.after(()=>delete globalThis.xveilCloud);
  const chat=dialog(docs);
  const create=JSON.stringify({peer:owner,create:{kind:"note",role:"editor"}});
  assert.equal(await dialog([],false).append(create),false);
  const invitation=await chat.append(create);
  assert.ok(invitation);
  const packet=JSON.parse(new TextDecoder().decode(invitation[0].packets[0]));
  assert.ok(packet.fid.startsWith("doc:"));
  assert.equal(invitation[0].receipt,packet.fid);
  assert.equal(JSON.parse(packet.b).ownerDocument,"CQ==");
  assert.doesNotMatch(packet.b,/local-key|editorDocument/);
  const restored=dialog(structuredClone(docs));
  await restored.present();
  assert.deepEqual(await restored.append(JSON.stringify({id:gid,retry:true})),invitation);
  assert.ok(chat.confirm(docs[0].out));
  const change=JSON.stringify({id:gid,version:view().version,access:"viewer"});
  assert.equal(await chat.append(JSON.stringify({id:gid,version:"stale",access:"viewer"})),false);
  const remote=dialog([{frame:base,id:gid}]);
  await remote.present();
  assert.equal(await remote.append(change),false);
  assert.equal(changes,0);
  const delivery=await chat.append(change);
  assert.equal(view().access,"viewer");
  assert.equal(docs[0].local,"local-key-two");
  assert.doesNotMatch(new TextDecoder().decode(delivery[0].packets[0]),/local-key/);
  const reopened=dialog(structuredClone(docs));
  await reopened.present();
  assert.deepEqual(await reopened.append(JSON.stringify({id:gid,retry:true})),delivery);
  assert.equal(changes,1);
  const old=docs[0].out;
  const revoke=await chat.append(JSON.stringify({id:gid,version:view().version,access:"revoke"}));
  assert.ok(revoke);
  assert.notEqual(docs[0].out,old);
  assert.equal(chat.confirm(old),false);
  assert.equal(view().access,"revoke");
  assert.ok(view().waiting);
  const pending=dialog(structuredClone(docs));
  await pending.present();
  assert.deepEqual(await pending.append(JSON.stringify({id:gid,retry:true})),revoke);
  assert.ok(pending.confirm(docs[0].out));
  assert.ok(!view().waiting);
});

for(const cloud of [false,true]){
  test((cloud?"document":"group")+" updates can pass two stalled transfers and still resume both",()=>{
    const read=snapshots(me,{cloud});
    const bundles=[1,2,3].map(version=>cloud ?
      {v:2,root:{did:gid},operations:[{version,text:m.desc}]} :
      {m,c:[{version}],g:[]});
    const frames=bundles.map(b=>groupFrames(b,me,cloud,true));
    for(const parts of frames) assert.equal(read(parts[0]),undefined);
    for(const i of [2,0,1]){
      const parts=frames[i];
      assert.equal(read(parts[0]),undefined);
      assert.deepEqual(parts.slice(1).map(read).filter(Boolean).map(b=>JSON.stringify(b)===JSON.stringify(bundles[i])),[true]);
    }
  });
}

test("partial snapshot budget favors recent progress and ignores duplicate traffic",()=>{
  const read=snapshots(me);
  const frames=Array.from({length:33},(_,i)=>groupFrames({m,c:[{i}],g:[]},me));
  for(const parts of frames.slice(0,32)) assert.equal(read(parts[0]),undefined);
  assert.equal(read(frames[0][1]),undefined);
  assert.equal(read(frames[1][0]),undefined);
  assert.equal(read(frames[32][0]),undefined);
  assert.equal(frames[0].slice(2).map(read).filter(Boolean).length,1);
  assert.equal(frames[1].slice(1).map(read).filter(Boolean).length,0);
  assert.equal(read(frames[1][0]).c[0].i,1);
  assert.equal(frames[32].slice(1).map(read).filter(Boolean).length,1);
});

test("two maximum partial snapshots fit, one more part evicts the least recently advanced",()=>{
  const read=snapshots(me);
  const large=i=>groupFrames({m,c:[{i,data:"x".repeat(455000)}],g:[]},me);
  const a=large(1), b=large(2);
  assert.equal(a.length,256);
  const c=groupFrames({m,c:[{i:3}],g:[]},me);
  for(const parts of [a,b]) for(const frame of parts.slice(0,-1)) assert.equal(read(frame),undefined);
  assert.equal(read(a[0]),undefined);
  assert.equal(read(c[0]),undefined);
  assert.equal(read(b.at(-1)).c[0].i,2);
  assert.equal(read(a.at(-1)),undefined);
  assert.equal(c.slice(1).map(read).at(-1).c[0].i,3);
  assert.equal(a.slice(0,-1).map(read).at(-1).c[0].i,1);
});

test("replayed fragments cannot extend a partial snapshot's lifetime",t=>{
  let time=0;
  t.mock.method(performance,"now",()=>time);
  const read=snapshots(me);
  const frames=groupFrames({m,c:[],g:[]},me);
  assert.equal(read(frames[0]),undefined);
  time=89000;
  assert.equal(read(frames[0]),undefined);
  time=90001;
  assert.deepEqual(frames.slice(1).map(read).filter(Boolean),[]);
  assert.deepEqual(read(frames[0]),{m,c:[],g:[]});
});
