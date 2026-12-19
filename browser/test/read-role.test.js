// Exercise the channel READING path with a bundle minted by the SHIPPED constructors.
// The earlier hand-written JSON was refused even at baseline; building ControlEntry
// objects and taking toJson() makes structural validity hold by construction.
//
// Pins the change under test: a log containing setRole is read, while an operation
// that clears the epoch grant is still refused.
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFileSync } from "node:fs";
import { execFileSync } from "node:child_process";
import { compile } from "../build/web/protocol/space.mjs";
import { ed25519 } from "@noble/curves/ed25519.js";

const app = await compile(readFileSync(new URL("../build/web/protocol/space.wasm", import.meta.url)));
// Dart captures Date.now when the WASM imports are constructed.
let policyTime;
const realNow=Date.now;
try {
  Date.now=()=>policyTime??realNow();
  (await app.instantiate({})).invokeMain();
} finally { Date.now=realNow; }

const root = new URL("..", import.meta.url).pathname;
function mint(op) {
  const out = execFileSync("dart", ["--packages=.dart_tool/package_config.json", "tool/mint_read_bundle.dart", op], {
    cwd: root,
    encoding: "utf8",
  });
  const line = out.split("\n").find((l) => l.startsWith("{"));
  assert.ok(line, "minter produced a bundle for " + op);
  return JSON.parse(line);
}

async function read(op, onOpen = () => {}) {
  const b = typeof op === "string" ? mint(op) : op;
  const ownerPk = new Uint8Array(Buffer.from(b.m.gpk, "base64"));
  const payload = new Uint8Array(Buffer.from(b.open, "base64"));
  globalThis.xveilVerifyEntry = (pk, msg, sig) =>
    pk.length === 32 && sig.length === 64 &&
    Buffer.from(pk).equals(Buffer.from(ownerPk)) &&
    ed25519.verify(sig, msg, pk, { zip215: false });
  globalThis.xveilVerifyOwn = b.own ? globalThis.xveilVerifyEntry : () => false;
  globalThis.xveilVerifyMember = () => false;
  globalThis.xveilSignRow = (bytes) => bytes;
  try {
    return await globalThis.xveilRead(
      JSON.stringify({ m: b.m, c: b.c, g: b.g ?? [], ke: b.ke, me: b.me, own: b.own ?? [], pk: b.m.gpk }),
      () => { onOpen(); return payload; },
    );
  } finally {
    delete globalThis.xveilVerifyEntry;
    delete globalThis.xveilVerifyOwn;
    delete globalThis.xveilVerifyMember;
    delete globalThis.xveilSignRow;
  }
}

test("a plain log is read, so the harness itself is sound", async () => {
  const out = await read("none");
  assert.ok(out, "baseline reading must work before anything else is claimed");
});

test("a log containing setRole is read, not refused", async () => {
  const out = await read("setRole");
  assert.ok(out, "one role change must not hide the whole channel");
});

test("an operation that clears the epoch grant is still refused", async () => {
  const out = await read("removeMember");
  assert.ok(!out, "the withdrawn member must not read");
  // Emptiness alone left the refusal undiagnosed before. Assert the reason actually
  // reported: the shared fold rejects this log, so the reader never reaches its own
  // admission gate. Saying "member=false" here would have been a claim about a gate
  // that was not reached.
  const why = globalThis.xveilReadRefusal();
  assert.equal(why, "control log did not verify");
});

test("a successful read reports no refusal, even after a refused one", async () => {
  await read("removeMember");
  const out = await read("none");
  assert.ok(out, "the plain log reads");
  assert.equal(globalThis.xveilReadRefusal(), "", "a stale reason must not survive success");
});

test("a REFERENCE attachment leaves the row readable and claims no bytes", async () => {
  const out = await read("none");
  assert.ok(out, "the channel must still read");
  const rows = JSON.parse(out).messages ?? [];
  const ref = rows.find((r) => r.body === "Со ссылкой");
  assert.ok(rows.some((r) => r.body === "Простое"), "the plain row is present");
  assert.ok(ref, "the reference row is present rather than dropping the channel");
  assert.equal(ref.attachment.reference, true);
  assert.equal(ref.attachment.name, "ref.bin");
  assert.match(ref.attachment.cid, /^[0-9a-f]{64}$/);
  // No bytes are claimed: a fetch has not happened.
  assert.equal("data" in ref.attachment, false);
  assert.equal("size" in ref.attachment, false);
});

test("a fresh owner key after withdrawal serves only the remaining roster", async () => {
  for (const op of ["removeOther", "banOther"]) {
    const result = await read(op);
    assert.ok(result, globalThis.xveilReadRefusal());
    const view = JSON.parse(result);
    assert.deepEqual(view.targets, ["01".repeat(32)]);
    assert.equal(view.messages[0].body, "Простое");
  }
  let opened = false;
  const withdrawn = mint("removedViewer");
  assert.equal(await read(withdrawn, () => { opened = true; }), "");
  assert.match(globalThis.xveilReadRefusal(), /recipient=false/);
  withdrawn.ke.recipient = withdrawn.me;
  assert.equal(await read(withdrawn, () => { opened = true; }), "");
  assert.equal(opened, false);
  assert.match(globalThis.xveilReadRefusal(), /member=false/);
});

test("a later role change preserves signed messages predating that change", async () => {
  const view = JSON.parse(await read("laterRole"));
  assert.equal(view.messages[0].body, "Простое");
  assert.equal(view.messages.length, 2);
});

test("signed owner moderation hides a row without breaking the following encrypted chain", async () => {
  const b = mint("moderated");
  b.own = b.g;
  b.g = [];
  const original = JSON.parse(await read({...b,c:b.c.slice(0,-1)}));
  assert.deepEqual(original.messages.map(r=>r.body),["Простое","Со ссылкой"]);
  const result = await read(b);
  assert.ok(result,globalThis.xveilReadRefusal());
  const view = JSON.parse(result);
  assert.deepEqual(view.messages.map(r=>r.body),["Со ссылкой"]);
  assert.ok(view.messages[0].attachment.reference);
  assert.ok(!await read({...b,own:[{...b.own[0],sig:b.own[1].sig},b.own[1]]}));
  assert.ok(!await read({...b,c:[...b.c.slice(0,-1),{...b.c.at(-1),sig:b.c[0].sig}]}));
});

test("linked channel writers keep independent chains across concurrent rows, replay and reopening",async()=>{
  const {readChannel, extendChannel}=await import("../src/spaces.js");
  const b=mint("none");
  const owner=Buffer.from(b.m.gpk,"base64");
  const authorize=(id,pk)=>id===b.m.owner && owner.equals(pk);
  const open=()=>new Uint8Array(Buffer.from(b.open,"base64"));
  const first=new Uint8Array(32).fill(17), second=new Uint8Array(32).fill(18);
  const signer=key=>({
    pk:ed25519.getPublicKey(key),
    sign:bytes=>ed25519.sign(bytes,key),
    member:(id,pk)=>id===b.me && Buffer.from(ed25519.getPublicKey(second)).equals(pk),
  });
  const a=signer(first), other=signer(second);
  const view=(source,device=a,draft)=>readChannel(source,b.me,authorize,open,device,draft);
  const initial=await view(b);
  assert.ok(initial,globalThis.xveilReadRefusal());
  assert.match(initial.audience,/^[0-9a-f]{64}$/);
  const draft=body=>({body,channel:initial.write[0],audience:initial.audience});
  let signatures=0;
  const tracked={...a,sign:bytes=>{signatures++;return a.sign(bytes);},
    signPost:bytes=>{signatures++;return a.sign(bytes);}};
  for (const audience of [undefined,"0".repeat(64)]) {
    for(const action of [draft("channel"),{post:true,operation:"publish",title:"",body:"post"},
                        {comment:"target",body:"reply"}]){
      assert.equal(await view(b,tracked,{...action,audience}),undefined);
      assert.equal(globalThis.xveilReadRefusal(),"community audience changed");
    }
  }
  assert.equal(signatures,0);
  const react={reaction:true,kind:"message",target:initial.messages[0].id,
    audience:initial.audience,emoji:"🧑🏽‍💻",previous:null};
  const reactor={...a,signReaction:bytes=>{signatures++;return a.sign(bytes);}};
  for (const invalid of [{target:"missing"},{kind:"spacePost"},{emoji:""},
        {previous:"👍"},{audience:"invalid"},{emoji:"unknown"}]) {
    assert.equal(await view(b,reactor,{...react,...invalid}),undefined);
  }
  assert.equal(signatures,0);
  const added=await view(b,reactor,react);
  assert.ok(added?.reactionRow,globalThis.xveilReadRefusal());
  const withReaction={...b,r:[added.reactionRow]};
  assert.deepEqual((await view(withReaction)).messages[0].reactions,[{emoji:"🧑🏽‍💻",count:1,mine:true}]);
  assert.equal(await view(withReaction,reactor,react),undefined);
  assert.equal(signatures,1);
  const removed=await view(withReaction,reactor,{...react,previous:"🧑🏽‍💻",emoji:""});
  assert.equal(removed.reactionRow.seq,1);
  assert.equal((await view({...b,r:[removed.reactionRow,added.reactionRow]})).messages[0].reactions,undefined);
  const local=(await view(b,a,draft("browser"))).row;
  const sibling=(await view(b,other,draft("phone"))).row;
  assert.equal(local.seq,0);
  assert.equal(sibling.seq,0);
  const held={...b,own:[local]};
  const delta={m:b.m,c:[],g:[sibling]};
  const combined=extendChannel(held,delta);
  assert.deepEqual(extendChannel(combined,delta),combined);
  const resumed=await view(JSON.parse(JSON.stringify(combined)),a,draft("browser 2"));
  assert.ok(resumed,globalThis.xveilReadRefusal());
  assert.deepEqual(resumed.messages.filter(m=>m.mine).map(m=>m.body).sort(),["browser","phone"]);
  assert.equal(resumed.row.seq,1);
  assert.ok(resumed.row.prev);
  assert.ok(await view({...combined,own:[local,resumed.row]}));
  assert.equal(await view(combined,{...a,member:()=>false}),undefined);
  assert.equal(await view({...combined,g:[...combined.g,sibling]}),undefined);
  const {conversation}=await import("../src/chat.js");
  const notices=[];
  const dialog=saved=>conversation(b.m.owner,()=>true,e=>notices.push(e),saved,{},b.me,authorize,open,{
    // Include a device document large enough to exercise multipart receipts
    // even when a member no longer echoes the owner's entire policy.
    ...a,signReaction:a.sign,canWrite:false,canWriteChannel:true,document:()=>new Uint8Array(1024),
  });
  const chat=dialog({accepted:true,roots:[{m:b.m,c:b.c,g:combined.g,ke:[b.ke],own:[local]}]});
  await chat.present();
  const reply=await chat.reply(JSON.stringify({...draft("after login"),gid:b.m.gid}));
  assert.equal(reply[0].id,b.m.owner);
  assert.ok(reply[0].packets.length>1);
  const parts=reply[0].packets.map(bytes=>JSON.parse(new TextDecoder().decode(bytes)));
  assert.ok(parts.every(frame=>frame.t===25 && JSON.parse(frame.b).a===1));
  assert.equal(new Set(parts.map(frame=>JSON.parse(frame.b).tid)).size,1);
  const delivery=await chat.react(JSON.stringify({...react,gid:b.m.gid}));
  assert.deepEqual(delivery.map(d=>d.id),[b.m.owner]);
  const {snapshots}=await import("../src/spaces.js");
  const receive=snapshots(b.m.owner);
  const reaction=delivery[0].packets.map(bytes=>receive(JSON.parse(new TextDecoder().decode(bytes)))).at(-1);
  assert.equal(reaction.r.length,1);
  assert.equal(reaction.r[0].author,b.me);
  assert.equal(reaction.r[0].emoji,undefined);
  assert.ok(reaction.r[0].enc.ct);
  const reopened=dialog(JSON.parse(chat.snapshot()));
  await reopened.present();
  const latest=JSON.parse(notices.findLast(e=>e.startsWith("chat:spaces:")).slice(12));
  assert.deepEqual(latest[0].messages.filter(m=>m.mine).map(m=>m.body).sort(),["after login","browser","phone"]);
  assert.deepEqual(latest[0].messages.find(m=>m.id===react.target).reactions,[{emoji:"🧑🏽‍💻",count:1,mine:true}]);
  let previous=react.emoji;
  for(let i=1;i<=130;i++){
    const emoji=i%2?"🔥":"👍";
    assert.ok(await reopened.react(JSON.stringify({...react,gid:b.m.gid,previous,emoji})));
    previous=emoji;
  }
  const compact=JSON.parse(reopened.snapshot());
  assert.deepEqual(compact.roots[0].r.map(row=>row.seq),[130]);
  const again=dialog(compact);
  await again.present();
  assert.ok(await again.react(JSON.stringify({...react,gid:b.m.gid,previous,emoji:previous})));
  assert.deepEqual(JSON.parse(again.snapshot()).roots[0].r.map(row=>row.seq),[131]);
  const fork=(await view(b,other,draft("fork"))).row;
  assert.equal(extendChannel(combined,{...delta,g:[fork]}),undefined);
});

test("full channel receipt covers verified rows on first delivery and replay only",async()=>{
  const {groupFrames}=await import("../src/spaces.js");
  const {conversation}=await import("../src/chat.js");
  const b=mint("none");
  const owner=Buffer.from(b.m.gpk,"base64");
  const authorize=(id,pk)=>id===b.m.owner && owner.equals(pk);
  const receipts=[];
  const chat=conversation(b.m.owner,(_,bytes)=>{
    const ack=JSON.parse(new TextDecoder().decode(bytes));
    assert.equal(ack.t,5);
    receipts.push(ack.i);
    return true;
  },()=>{},{accepted:true},{},b.me,authorize,()=>new Uint8Array(Buffer.from(b.open,"base64")),
    {pk:new Uint8Array(32),document:()=>new Uint8Array([42])});
  const full={m:b.m,c:b.c,g:b.g,ke:[b.ke],r:[]};
  async function send(bundle){
    const frames=groupFrames(bundle,b.me,false,true);
    assert.ok(frames.length>1);
    for(const frame of frames.slice(1)) await chat.receive(Buffer.from(JSON.stringify(frame)));
    const count=receipts.length;
    await chat.receive(Buffer.from(JSON.stringify(frames[0])));
    return {count,id:"grpa:"+JSON.parse(frames[0].b).tid};
  }
  const {count,id}=await send(full);
  assert.equal(count,0);
  assert.deepEqual(receipts,[id]);
  await send(full);
  assert.deepEqual(receipts,[id,id]);
  await send({...full,pc:[{}]});
  await send({...full,pr:[{}]});
  await send({...full,p:[{seq:0,sig:"bad"}]});
  await send({...full,r:[{}]});
  await send({...full,cke:[{}]});
  await send({...full,docs:{[b.me]:"Kw=="}});
  await send({...full,docs:{[b.me]:"unverified"}});
  await send({...full,g:[{...b.g[0],sig:b.g[1].sig},b.g[1]]});
  assert.deepEqual(receipts,[id,id]);
  const echo=await send({...full,pc:[],pr:[],docs:{[b.me]:"Kg=="}});
  assert.deepEqual(receipts,[id,id,echo.id]);
  assert.equal(JSON.parse(chat.snapshot()).roots[0].docs?.[b.me],undefined);
});

test("encrypted reactions survive replay and reopen, reject forgery and fold removals",async()=>{
  const {groupFrames}=await import("../src/spaces.js");
  const {conversation}=await import("../src/chat.js");
  const b=mint("reactions");
  const owner=Buffer.from(b.m.gpk,"base64"), receipts=[], notices=[];
  function make(saved={accepted:true}) {
    return conversation(b.m.owner,(_,bytes)=>{
      const ack=JSON.parse(new TextDecoder().decode(bytes));
      assert.equal(ack.t,5);
      receipts.push(ack.i);
      return true;
    },event=>notices.push(event),saved,{},b.me,(id,pk)=>id===b.m.owner && owner.equals(pk),
    ()=>new Uint8Array(Buffer.from(b.open,"base64")),{pk:new Uint8Array(32)});
  }
  let chat=make();
  async function send(rows,full=false){
    const bundle=full?{m:b.m,g:b.g,c:b.c,ke:[b.ke],r:rows}:{m:b.m,g:[],c:[],r:rows};
    for (const frame of groupFrames(bundle,b.me,false,true))
      await chat.receive(Buffer.from(JSON.stringify(frame)));
  }
  function visible(){
    const view=JSON.parse(notices.findLast(e=>e.startsWith("chat:spaces:")).slice(12))[0];
    return view.messages[0].reactions;
  }
  await send([b.r[0]],true);
  assert.deepEqual(visible(),[{emoji:"👍",count:1,mine:false}]);
  assert.equal(receipts.length,1);
  await send([{...b.r[1],sig:b.r[2].sig}]);
  assert.equal(receipts.length,1);
  await send([b.r[1]]);
  assert.equal(receipts.length,2);
  assert.equal(visible()[0].emoji,"🔥");
  await send([b.r[2]]);
  assert.equal(receipts.length,3);
  assert.equal(visible(),undefined);
  const saved=JSON.parse(chat.snapshot());
  assert.deepEqual(saved.roots[0].r,[b.r[2]]);
  chat=make(saved);
  notices.length=0;
  await chat.present();
  await send([b.r[0]],true);
  assert.equal(visible(),undefined);
  assert.equal(receipts.length,4);
  await send(b.r,true);
  await send([b.r[1]]);
  assert.equal(receipts.length,6);
  await send([{...b.r[0],sig:b.r[1].sig}],true);
  assert.equal(receipts.length,6);
  assert.equal(visible(),undefined);
  assert.deepEqual(JSON.parse(chat.snapshot()).roots[0].r,[b.r[2]]);
});

test("reaction compaction preserves a clock-skewed sequence head and removal",async()=>{
  const {readChannel}=await import("../src/spaces.js");
  const b=mint("manyReactions");
  const owner=Buffer.from(b.m.gpk,"base64");
  const view=await readChannel(b,b.me,(id,pk)=>id===b.m.owner && owner.equals(pk),
    ()=>new Uint8Array(Buffer.from(b.open,"base64")),{pk:new Uint8Array(32)});
  assert.deepEqual(view?.keepReactions,[150,151]);
  assert.equal(view.messages[0].reactions,undefined);
});

for(const [size,fixture] of [[32,"legacyFullGroup"],[33,"expandedGroup"],[64,"fullGroup"]])
test(size+" members get addressed channel deltas, no partial send and no owner log replay",async()=>{
  const {conversation}=await import("../src/chat.js");
  const {snapshots}=await import("../src/spaces.js");
  const b=mint(fixture);
  const owner=Buffer.from(b.m.gpk,"base64"), key=new Uint8Array(32).fill(44);
  const pk=ed25519.getPublicKey(key), other="04".repeat(32);
  const authorize=(id,k)=>id===b.m.owner && owner.equals(k);
  const open=()=>new Uint8Array(Buffer.from(b.open,"base64"));
  const events=[];
  let missing=other, signatures=0;
  const dialog=(me,ke,signer)=>conversation(b.m.owner,()=>true,e=>events.push(e),
    {accepted:true,roots:[{m:b.m,c:b.c,g:b.g,ke:[ke],own:[]}]},{},me,authorize,open,signer);
  const chat=dialog(b.me,b.ke,{pk,canWriteChannel:true,document:()=>new Uint8Array([9]),
    available:id=>id!==missing,sign:bytes=>{signatures++;return ed25519.sign(bytes,key);}});
  await chat.present();
  const view=JSON.parse(await read(b));
  const draft=JSON.stringify({body:"for everyone",gid:b.m.gid,channel:view.write[0],audience:view.audience});
  assert.equal(chat.communityRecipients(draft),undefined);
  assert.equal(await chat.reply(draft),false);
  assert.equal(signatures,0);
  missing=null;
  const targets=chat.communityRecipients(draft);
  assert.equal(new Set(targets).size,size-1);
  assert.ok(!targets.includes(b.me));
  const replies=await chat.reply(draft);
  assert.deepEqual(replies.map(d=>d.id),targets);
  assert.equal(signatures,1);
  const receiver=dialog(other,b.otherKe,{pk:new Uint8Array(32),member:(id,k,doc)=>
    id===b.me && Buffer.from(pk).equals(k) && doc[0]===9});
  await receiver.present();
  const inbound=conversation(b.me,()=>true,()=>{},{accepted:true},{},other,authorize,open,{
    route:(sender,gid,bundle)=>sender===b.me && gid===b.m.gid && receiver.applyDelta(bundle),
  });
  for (const {id,packets} of replies) {
    const receive=snapshots(id);
    const frames=packets.map(bytes=>JSON.parse(new TextDecoder().decode(bytes)));
    const delta=frames.map(receive).at(-1);
    assert.deepEqual(delta.c,[]);
    assert.equal(delta.g[0].author,b.me);
    if(id===other) for (const packet of packets) await inbound.receive(packet);
  }
  assert.equal(JSON.parse(receiver.snapshot()).roots[0].g.at(-1).author,b.me);
  const latest=JSON.parse(events.findLast(e=>e.startsWith("chat:spaces:")).slice(12));
  assert.equal(latest[0].messages.at(-1).body,"for everyone");
});

test("65 members can read without sending to a partial audience",async()=>{
  const over=JSON.parse(await read("overGroup"));
  assert.ok(over.messages.length>0);
  assert.equal(over.tooLarge,true);
  assert.equal(over.write?.length??0,0);
  assert.ok(!over.react && !over.publish && !over.comment);
});

test("owner channel changes preserve the epoch and enforce history before exposing files",async()=>{
  const {groupFrames}=await import("../src/spaces.js");
  const {conversation}=await import("../src/chat.js");
  const b=mint("channels");
  const owner=Buffer.from(b.m.gpk,"base64"), notices=[];
  const authorize=(id,pk)=>id===b.m.owner && owner.equals(pk);
  function open(saved={accepted:true}){
    return conversation(b.m.owner,()=>true,event=>notices.push(event),saved,{},b.me,authorize,
      ()=>new Uint8Array(Buffer.from(b.open,"base64")),{pk:new Uint8Array(32)});
  }
  let chat=open();
  function view(){
    return JSON.parse(notices.findLast(e=>e.startsWith("chat:spaces:")).slice(12))[0];
  }
  async function send(count){
    const bundle={m:b.m,c:b.c.slice(0,count),g:count===3?b.g:[]};
    if(count===3) bundle.ke=[b.ke];
    for(const frame of groupFrames(bundle,b.me,false,true)) await chat.receive(Buffer.from(JSON.stringify(frame)));
    return view();
  }
  const first=await send(3);
  assert.equal(first.messages.length,2);
  const added=await send(4);
  assert.equal(added.channels.length,2);
  assert.equal(added.messages.length,2);
  assert.notEqual(added.audience,first.audience);
  const updated=await send(5);
  assert.ok(updated.channels.some(c=>c.name==="renamed"));
  assert.equal(updated.messages.length,2);
  assert.deepEqual((await send(6)).messages.map(m=>m.body),["Со ссылкой"]);
  const archived=await send(7);
  assert.deepEqual(archived.channels.map(c=>c.name),["other"]);
  assert.deepEqual(archived.messages,[]);
  assert.deepEqual(archived.rights.write,archived.channels.map(c=>c.id));
  chat=open(JSON.parse(chat.snapshot()));
  notices.length=0;
  await chat.present();
  assert.deepEqual(view().messages,[]);
  assert.deepEqual((await send(5)).messages,[]);
  assert.equal((await send(8)).messages.length,2);
});

test("administrator can create, edit, archive and restore text channels, ordinary members cannot sign",async()=>{
  const {readChannel}=await import("../src/spaces.js");
  const b=mint("none"),owner=Buffer.from(b.m.gpk,"base64"),seed=new Uint8Array(32).fill(17);
  let count=0;
  const signer={pk:ed25519.getPublicKey(seed),signChannelControl:bytes=>{count++;return ed25519.sign(bytes,seed);}};
  const view=(source,draft)=>readChannel(source,b.me,(id,pk)=>id===b.m.owner && owner.equals(pk),
    ()=>new Uint8Array(Buffer.from(b.open,"base64")),signer,draft);
  let state=await view(b);
  const draft={manageChannel:true,action:"create",audience:state.audience,name:"Новости",description:"Тест"};
  const member=mint("laterRole");
  assert.equal(await view(member,{...draft,audience:(await view(member)).audience}),undefined);
  assert.equal(await view(b,{...draft,name:"  "}),undefined);
  assert.equal(await view(b,{...draft,id:state.manageChannels[0].cid,action:"archive"}),undefined);
  assert.equal(count,0);
  let id;
  for(const action of ["create","edit","archive","restore","default"]){
    const row=(await view(b,{...draft,action,id,audience:state.audience,name:action}))?.channelControl;
    assert.ok(row,globalThis.xveilReadRefusal());
    id??=row.channel.cid;
    assert.equal(row.channel.cid,id);
    b.c.push(row);
    state=await view(b);
    assert.ok(state,globalThis.xveilReadRefusal());
    assert.equal(state.write.includes(id),action!=="archive");
    assert.equal(state.manageChannels.find(c=>c.cid===id).default,action==="default");
    assert.equal(await view(b,draft),undefined);
  }
  assert.equal(count,5);
  b.c.at(-1).channel.name="forged";
  assert.equal(await view(b),undefined);
});

test("the first channel is a profile, subsequent owner controls are verified deltas",async()=>{
  const {groupFrames}=await import("../src/spaces.js");
  const {conversation}=await import("../src/chat.js");
  const b=mint("channels"),notices=[],receipts=[];
  const chat=conversation(b.m.owner,(_,bytes)=>{
    receipts.push(JSON.parse(new TextDecoder().decode(bytes)).t);
    return true;
  },e=>notices.push(e),{accepted:true},{},b.me,(id,pk)=>id===b.m.owner &&
    Buffer.from(b.m.gpk,"base64").equals(pk),()=>new Uint8Array(Buffer.from(b.open,"base64")),
    {pk:new Uint8Array(32)});
  const send=async bundle=>{
    for(const f of groupFrames({m:b.m,g:[],...bundle},b.me,false,true))
      await chat.receive(Buffer.from(JSON.stringify(f)));
    return JSON.parse(notices.findLast(e=>e.startsWith("chat:spaces:")).slice(12))[0];
  };
  const initial=await send({c:[b.c[0]]});
  assert.equal(initial.name,b.m.name);
  assert.deepEqual(initial.messages,[]);
  assert.equal((await send({c:b.c.slice(0,3),g:b.g,ke:[b.ke]})).messages.length,2);
  assert.equal((await send({c:[b.c[3]]})).channels.length,2);
  const count=receipts.length;
  const bad={...b.c[4],sig:b.c[0].sig};
  const refused=await send({c:[bad]});
  assert.equal(receipts.length,count);
  assert.equal(refused.channels[0].name,"general");
  assert.equal((await send({c:[b.c[4]]})).channels[0].name,"renamed");
  assert.equal(receipts.length,count+1);
});

test("signed categories preserve nesting rules, movement, archive and viewing order",async()=>{
  const {readChannel,signedChannels}=await import("../src/spaces.js");
  const b=mint("none"),owner=Buffer.from(b.m.gpk,"base64"),seed=new Uint8Array(32).fill(17);
  let count=0;
  const signer={pk:ed25519.getPublicKey(seed),signChannelControl:bytes=>{count++;return ed25519.sign(bytes,seed);}};
  const authorized=(id,pk)=>id===b.m.owner && owner.equals(pk);
  const view=draft=>readChannel(b,b.me,authorized,
    ()=>new Uint8Array(Buffer.from(b.open,"base64")),signer,draft);
  const change=async(action,id,category,refuse=false)=>{
    const {audience}=await view(),before=count;
    const result=await view({manageChannel:true,action,id,category,audience,name:action,description:""});
    if(refuse){
      assert.equal(result,undefined);
      assert.equal(count,before);
      return;
    }
    assert.ok(result?.channelControl,globalThis.xveilReadRefusal());
    b.c.push(result.channelControl);
    return result.channelControl.channel.cid;
  };
  const root=await change("createCategory");
  assert.ok(!(await view()).write.includes(root));
  await change("default",root,undefined,true);
  await change("createCategory",undefined,root,true);
  const child=await change("create",undefined,root);
  await change("edit",child,child,true);
  await change("archive",root,undefined,true);
  assert.ok((await view()).manageChannels.find(c=>c.cid===root).hasChildren);
  const list=()=>signedChannels(b.m,b.c,authorized,b.me,signer);
  const visible=list(),i=visible.findIndex(c=>c.id===root);
  assert.equal(visible[i].kind,"category");
  assert.equal(visible[i+1].category,root);
  await change("edit",child,"");
  assert.equal(list().find(c=>c.id===child).category,undefined);
  await change("archive",root);
  await change("edit",child,root,true);
  assert.ok(!list().some(c=>c.id===root));
  await change("restore",root);
  await change("edit",root);
  await change("edit",child,root);
  assert.equal(list().find(c=>c.id===child).category,root);
});

test("sealed channel creation and rotation preserve open channels without a private grant",async()=>{
  const {groupFrames}=await import("../src/spaces.js");
  const {conversation}=await import("../src/chat.js");
  const b=mint("mixed"),notices=[],receipts=[];
  const open=saved=>conversation(b.m.owner,(_,bytes)=>{
    receipts.push(JSON.parse(new TextDecoder().decode(bytes)).t);
    return true;
  },e=>notices.push(e),saved,{},b.me,(id,pk)=>id===b.m.owner &&
    Buffer.from(b.m.gpk,"base64").equals(pk),()=>new Uint8Array(Buffer.from(b.open,"base64")),
    {pk:new Uint8Array(32)});
  let chat=open({accepted:true});
  const view=()=>JSON.parse(notices.findLast(e=>e.startsWith("chat:spaces:")).slice(12))[0];
  const send=async bundle=>{
    for(const f of groupFrames({m:b.m,g:[],...bundle},b.me,false,true))
      await chat.receive(Buffer.from(JSON.stringify(f)));
    return view();
  };
  const initial=await send({c:b.c.slice(0,3),g:b.g,ke:[b.ke]});
  const created=await send({c:[b.c[3]]});
  assert.notEqual(created.audience,initial.audience);
  const count=receipts.length;
  assert.equal((await send({c:[{...b.c[4],sig:b.c[0].sig}]})).audience,created.audience);
  assert.equal(receipts.length,count);
  const rotated=await send({c:[b.c[4]]});
  assert.notEqual(rotated.audience,created.audience);
  assert.equal(receipts.length,count+1);
  chat=open(JSON.parse(chat.snapshot()));
  notices.length=0;
  await chat.present();
  for(const entry of [created,rotated,view()]){
    assert.deepEqual(entry.channels.map(c=>c.name),["general"]);
    assert.deepEqual(entry.rights.write,entry.channels.map(c=>c.id));
    assert.deepEqual(entry.messages.map(m=>m.body),["Простое","Со ссылкой"]);
  }
  assert.equal(view().audience,rotated.audience);
  assert.equal(JSON.parse(await read(b)).audience,rotated.audience);
  chat=open({accepted:true});
  await send({c:b.c.slice(0,3),g:b.g,ke:[b.ke]});
  const prefix=await send({c:b.c});
  assert.equal(prefix.audience,rotated.audience);
  assert.equal(prefix.messages.length,2);
});

test("protected channel messages need the current signed grant even across cold starts",async()=>{
  const {groupFrames}=await import("../src/spaces.js");
  const {conversation}=await import("../src/chat.js");
  const b=mint("mixed"),notices=[],receipts=[],keys=[];
  const open=saved=>conversation(b.m.owner,(_,bytes)=>{
    receipts.push(JSON.parse(new TextDecoder().decode(bytes)).t);
    return true;
  },e=>notices.push(e),saved,{},b.me,(id,pk)=>id===b.m.owner &&
    Buffer.from(b.m.gpk,"base64").equals(pk),blob=>{
      const key=new Uint8Array(Buffer.from(blob[0]===9?b.open:b.opened[blob[0]-1],"base64"));
      keys.push(key);
      return key;
    },{pk:new Uint8Array(32)});
  let chat=open({accepted:true});
  const view=()=>JSON.parse(notices.findLast(e=>e.startsWith("chat:spaces:")).slice(12))[0];
  const send=async bundle=>{
    for(const f of groupFrames({m:b.m,g:[],...bundle},b.me,false,true))
      await chat.receive(Buffer.from(JSON.stringify(f)));
    return view();
  };
  async function reopen(){
    const saved=chat.snapshot();
    assert.doesNotMatch(saved,/sealed text|members only/);
    for(const key of b.opened) assert.ok(!saved.includes(key));
    chat=open(JSON.parse(saved));
    notices.length=0;
    await chat.present();
    return view();
  }
  const initial={r:b.r,c:b.c.slice(0,4),g:[...b.g,b.hidden[0]],ke:[b.ke],cke:[b.ownerGrants[0],b.cke[0]]};
  await send(initial);
  assert.equal(receipts.length,1,globalThis.xveilReadRefusal());
  for(const entry of [view(),await reopen()]){
    assert.deepEqual(entry.channels.map(c=>c.name),["general","members only 1"]);
    assert.equal(entry.channels[1].protected,true);
    assert.deepEqual(new Set(entry.rights.write),new Set(entry.channels.map(c=>c.id)));
    assert.equal(entry.messages[2].body,"sealed text 1");
    // Valid membership reaction to the exact private reference, wrong scope.
    assert.equal(JSON.parse(chat.snapshot()).roots[0].r[0].v,4);
    assert.equal(entry.messages[2].reactions,undefined);
  }
  await send({c:[b.c[4]]});
  const count=receipts.length;
  assert.equal(count,2);
  for(const entry of [view(),await reopen(),await send(initial)]){
    assert.deepEqual(entry.channels.map(c=>c.name),["general"]);
    assert.equal(entry.messages.length,2);
  }
  const next={c:b.c,cke:[b.cke[1],b.ownerGrants[1]],g:[...initial.g,b.hidden[1]]};
  for(const wrong of [{recipient:b.m.owner},{proof:[]},{sealed:b.cke[0].sealed}]){
    const before=receipts.length;
    await send({...next,cke:[{...b.cke[1],...wrong}]});
    assert.equal(receipts.length,before);
    assert.equal(view().channels.length,1);
  }
  const before=receipts.length;
  await send(next);
  assert.equal(receipts.length,before+1,globalThis.xveilReadRefusal());
  assert.ok(Buffer.byteLength(chat.snapshot())>96000);
  assert.equal((await reopen()).channels[1].name,"members only 2");
  assert.deepEqual(view().messages.slice(2).map(m=>m.body),["sealed text 1","sealed text 2"]);
  assert.ok(keys.every(key=>key.every(byte=>byte===0)));
  // A restricted reaction must never produce a public projection.
  const {readChannel}=await import("../src/spaces.js");
  let signed=0;
  const root=JSON.parse(chat.snapshot()).roots[0];
  const sign=()=>{signed++;return new Uint8Array(64);};
  const check=draft=>readChannel({...root,ke:root.ke[0]},b.me,
    (id,pk)=>id===b.m.owner && Buffer.from(b.m.gpk,"base64").equals(pk),
    blob=>new Uint8Array(Buffer.from(blob[0]===9?b.open:b.opened[blob[0]-1],"base64")),
    {pk:new Uint8Array(32),sign,signReaction:sign},draft);
  const current=await check();
  const last=current.messages.at(-1);
  assert.equal(last.protected,true);
  assert.equal(await check({reaction:true,kind:"message",target:last.id,
    audience:current.audience,previous:null,emoji:"👍",publicReaction:true}),undefined);
  assert.equal(await check({body:"private",channel:last.channel,audience:"stale"}),undefined);
  assert.equal(signed,0);
  const data="D".repeat(480000);
  chat=open({accepted:true,lines:[{data}]});
  const ackCount=receipts.length;
  await send({...next,cke:[...initial.cke,...next.cke]});
  assert.equal(receipts.length,ackCount);
  assert.equal(JSON.parse(chat.snapshot()).lines[0].data,data);
});

test("restricted replies use only granted recipients and never leak into a later ordinary delta",async()=>{
  const {conversation}=await import("../src/chat.js");
  const {snapshots}=await import("../src/spaces.js");
  const b=mint("restrictedSubset"), other="04".repeat(32), events=[];
  const authorize=(id,k)=>id===b.m.owner && Buffer.from(b.m.gpk,"base64").equals(k);
  const open=blob=>new Uint8Array(Buffer.from(blob[0]===9?b.open:b.opened[blob[0]-1],"base64"));
  const key=new Uint8Array(32).fill(44),pk=ed25519.getPublicKey(key);
  let online=false;
  const start=(saved)=>conversation(b.m.owner,()=>true,e=>events.push(e),saved,{},b.me,authorize,open,{
    pk,canWriteChannel:true,document:()=>new Uint8Array([9]),available:()=>online,
    signReaction:bytes=>ed25519.sign(bytes,key),
    sign:bytes=>ed25519.sign(bytes,key),
  });
  const held={m:b.m,c:b.c.slice(0,-1),g:b.g,ke:[b.ke],own:[],cke:[b.cke[0]]};
  let chat=start({accepted:true,roots:[held]});
  await chat.present();
  const view=()=>JSON.parse(events.findLast(e=>e.startsWith("chat:spaces:")).slice(12))[0];
  const [ordinary,hidden]=view().channels;
  assert.deepEqual(view().write,[hidden.id]);
  const draft=(channel,body)=>JSON.stringify({gid:b.m.gid,audience:view().audience,channel:channel.id,body});
  const unpack=({id,packets})=>packets.map(bytes=>JSON.parse(new TextDecoder().decode(bytes))).map(snapshots(id)).at(-1);
  const stale=draft(hidden,"before rotation");
  const issued=held.c.at(-1).ts;
  try {
    policyTime=issued-6000;
    assert.equal(await chat.reply(stale),false);
    policyTime=issued-2800;
    const row=unpack((await chat.reply(stale))[0]).g[0];
    assert.equal(row.cepoch,1);
    assert.equal(row.ts,issued);
  } finally { policyTime=undefined; }
  const oldTarget=view().messages.find(m=>m.protected && m.mine).id;
  const before=JSON.stringify({gid:b.m.gid,audience:view().audience,kind:"message",
    target:oldTarget,emoji:"👍",previous:null});
  let oldReaction;
  try {
    policyTime=issued-2800;
    oldReaction=unpack((await chat.react(before))[0]);
    assert.equal(oldReaction.r[0].ts,issued);
  } finally { policyTime=undefined; }
  assert.equal(oldReaction.r[0].cepoch,1);
  const staleRemoval=JSON.stringify({...JSON.parse(before),emoji:"",previous:"👍"});
  assert.ok(await chat.applyDelta({m:b.m,c:[b.c.at(-1)],g:[]}));
  assert.equal(await chat.reply(stale),false);
  assert.equal(view().messages.some(m=>m.protected),false);
  assert.equal(await chat.react(staleRemoval),false);
  const {groupFrames}=await import("../src/spaces.js");
  for(const packet of groupFrames({m:b.m,c:b.c,g:b.g,ke:[b.ke],cke:[b.cke[1]]},b.me,false,true))
    await chat.receive(Buffer.from(JSON.stringify(packet)));
  assert.equal(await chat.reply(stale),false);
  assert.equal(await chat.react(staleRemoval),false);
  const removal=await chat.react(JSON.stringify({...JSON.parse(staleRemoval),audience:view().audience}));
  assert.equal(unpack(removal[0]).r[0].cepoch,2);
  assert.ok(await chat.applyDelta(oldReaction));
  assert.equal(view().messages.find(m=>m.id===oldTarget).reactions,undefined);
  for(const [index,text] of ["first private","second private"].entries()){
    const request=draft(hidden,text);
    assert.deepEqual(chat.communityRecipients(request,"channel"),[b.m.owner]);
    const delivered=await chat.reply(request);
    assert.deepEqual(delivered.map(d=>d.id),[b.m.owner]);
    const delta=unpack(delivered[0]);
    assert.equal(delta.g.length,index+1);
    assert.ok(delta.g.every(m=>m.v===3 && m.cepoch===2 && m.channel===hidden.id));
    assert.equal(delta.g.at(-1).prev.length,index*64);
    assert.ok(!chat.snapshot().includes(text));
    chat=start(JSON.parse(chat.snapshot()));
    await chat.present();
    assert.equal(view().messages.at(-1).body,text);
  }
  const target=view().messages.at(-1).id;
  const react=(emoji,previous=null)=>JSON.stringify({gid:b.m.gid,audience:view().audience,kind:"message",target,emoji,previous});
  assert.equal(view().react,false);
  assert.deepEqual(view().protectedReact,[hidden.id]);
  assert.deepEqual(chat.communityRecipients(react("🔥"),"groupReaction"),[b.m.owner]);
  for(const [request,mine] of [[react("🔥"),true],[react("","🔥"),false]]){
    const deliveries=await chat.react(request);
    assert.deepEqual(deliveries.map(d=>d.id),[b.m.owner]);
    const delta=unpack(deliveries[0]);
    assert.equal(delta.r.length,1);
    const [row]=delta.r;
    assert.equal(row.v,7);
    assert.equal(row.cid,hidden.id);
    assert.equal(row.cepoch,2);
    assert.ok(!JSON.stringify(delta).includes("🔥"));
    assert.equal(delta.pr,undefined);
    chat=start(JSON.parse(chat.snapshot()));
    await chat.present();
    assert.equal(!!view().messages.at(-1).reactions?.[0].mine,mine);
  }
  assert.equal(await chat.react(react("👍","🔥")),false);
  online=true;
  const replies=await chat.reply(draft(ordinary,"for everyone"));
  assert.equal(replies.length,2);
  for(const delivery of replies){
    const delta=unpack(delivery);
    assert.deepEqual(delta.g.map(m=>[m.v,m.seq]),[[2,3]]);
    assert.ok(!JSON.stringify(delta).includes(hidden.id));
  }
  const receiver=conversation(b.m.owner,()=>true,e=>events.push(e),
    {accepted:true,roots:[{m:b.m,c:b.c,g:b.g,ke:[b.otherKe],own:[]}]},{},other,authorize,()=>new Uint8Array(Buffer.from(b.open,"base64")),
    {pk:new Uint8Array(32),member:(id,k,doc)=>id===b.me && Buffer.from(pk).equals(k) && doc[0]===9});
  await receiver.present();
  assert.ok(await receiver.applyDelta(unpack(replies.find(d=>d.id===other))));
  assert.equal(view().messages.at(-1).body,"for everyone");
  assert.ok(!view().messages.some(m=>m.protected));
});
