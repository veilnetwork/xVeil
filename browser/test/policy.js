// Run after the production build so this uses the same Dart WASM as Chrome.
import { readFileSync } from "node:fs";
import { createHash, generateKeyPairSync, sign } from "node:crypto";
import assert from "node:assert/strict";
import { compile } from "../build/web/protocol/space.mjs";
import { signedChannels } from "../src/spaces.js";

const app=await compile(readFileSync("build/web/protocol/space.wasm"));
(await app.instantiate({})).invokeMain();
const {privateKey,publicKey}=generateKeyPairSync("ed25519");
const key=publicKey.export({format:"der",type:"spki"}).subarray(-32);
const gpk=key.toString("base64");
const owner="1".repeat(64),gid="2".repeat(64);
const signature=obj=>sign(null,Buffer.from(JSON.stringify(obj)),privateKey).toString("base64");
const m={v:3,kind:"xveil.space",gid,owner,gpk,name:"Community",ts:1,alg:"ed25519",desc:"",visibility:"private",discoverable:false};
m.msig=signature(m);
const cid=createHash("sha256").update("xveil.space.default-channel.v1:"+gid).digest("hex");
const channel={v:1,sid:gid,cid,kind:"text",name:"general",desc:"",position:0,default:true,archived:false,history:"fromJoin",creator:owner,createdAt:1};
const entry={v:2,gid,author:owner,seq:0,prev:"",op:"createChannel",channel,pv:0,ts:1};
const signed=e=>({...e,sig:signature(e),apk:gpk});
const bound=(id,k)=>owner===id && key.equals(k);
assert.deepEqual(signedChannels(m,[signed(entry)],bound),[{id:cid,name:"general"}]);
assert.equal(signedChannels(m,[signed(entry)],()=>false),undefined);
assert.equal(signedChannels(m,[{...signed(entry),channel:{...channel,name:"fake"}}],bound),undefined);
assert.equal(signedChannels(m,[signed({...entry,seq:3})],bound),undefined);
assert.equal(signedChannels(m,[signed({...entry,author:gid})],bound),undefined);
console.log("Shared Dart policy: valid channel accepted, bad key, tampering, gap and wrong author refused");

// A signed access chain can close access even if expired device keys
// prevent reopening the history. It cannot grant access by itself.
const {readNote,groupFrames}=await import("../src/spaces.js");
const {sharedNotes}=await import("../src/notes.js");
const me="3".repeat(64),control="4".repeat(64),ekc="5".repeat(64),ekh="6".repeat(64);
const rootFields={v:1,did:gid,owner,kind:"note",codec:"xveil.note.rga.v1",epoch:0,ekc,ekh,control,ts:1};
const root={v:1,did:gid,owner,opk:gpk,...rootFields,sig:signature(rootFields)};
const grant={v:1,did:gid,author:owner,seq:0,prev:control,id:"7".repeat(64),epoch:0,next:1,
  op:"grant",target:me,role:"editor",ekc,ekh,frontier:{},ts:2};
const row=c=>({...c,apk:gpk,sig:signature(c)});
const prev=createHash("sha256").update("xveil.cloud-document.control.v1\0")
  .update(JSON.stringify(grant)).update(key).update(Buffer.from(signature(grant),"base64")).digest("hex");
const revoke={v:1,did:gid,author:owner,seq:1,prev,id:"8".repeat(64),epoch:1,next:2,
  op:"revoke",target:me,ekc,ekh,frontier:{[me]:{seq:0,hash:"9".repeat(64)}},ts:3};
const proof={v:2,kind:"snapshot",root,controls:[row(grant),row(revoke)],operations:[],envelopes:[],payloads:[]};
const check=f=>readNote(f,owner,me,bound,()=>{throw Error("no key");});
const denial=await check(proof);
assert.equal(denial?.revoked,true);
assert.equal(denial.log[0],prev);
assert.equal(await check({...proof,controls:[row(grant)]}),undefined);
assert.equal(await check({...proof,controls:[row(grant),row({...revoke,prev:gid})]}),undefined);
assert.equal(await check({...proof,controls:[row(grant),{...row(revoke),sig:signature(grant)}]}),undefined);
assert.equal(await check({...proof,controls:[row(revoke)]}),undefined);
const held={id:gid,frame:{...proof,controls:[row(grant)]},out:"pending"};
const docs=[held],events=[],acks=[];
const dialog=sharedNotes(docs,owner,me,bound,()=>{throw Error("no key");},w=>acks.push(w),e=>events.push(e));
await dialog.present();
async function largeSnapshot(last){
  let changed=false;
  for(const part of groupFrames({...proof,controls:[row(grant),last],payloads:["x".repeat(100000)]},me,true))
    changed=await dialog.receive(part)||changed;
  return changed;
}
assert.equal(await largeSnapshot({...row(revoke),sig:signature(grant)}),false);
assert.equal(docs[0],held);
// Even a genuine withdrawal from a different branch cannot erase this grant.
const otherGrant={...grant,id:"a".repeat(64)};
const otherPrev=createHash("sha256").update("xveil.cloud-document.control.v1\0")
  .update(JSON.stringify(otherGrant)).update(key).update(Buffer.from(signature(otherGrant),"base64")).digest("hex");
const fork={...proof,controls:[row(otherGrant),row({...revoke,prev:otherPrev})]};
assert.equal((await check(fork))?.revoked,true);
for(const part of groupFrames(fork,me,true)) assert.equal(await dialog.receive(part),false);
assert.equal(docs[0],held);
assert.equal(await largeSnapshot(row(revoke)),true);
assert.equal(docs[0].revoked,true);
assert.equal(docs[0].frame,undefined);
assert.equal(docs[0].out,undefined);
assert.equal(acks.length,0);
assert.equal(events.at(-1),"chat:documents:[]");
console.log("Verified signed withdrawal without readable history and rejected forged or incomplete controls");
