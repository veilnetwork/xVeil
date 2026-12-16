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
