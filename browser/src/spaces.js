import { sha256 } from "@noble/hashes/sha2.js";
import { bytesToHex, utf8ToBytes } from "@noble/hashes/utils.js";
import { ed25519 } from "@noble/curves/ed25519.js";

const hash=/^[0-9a-f]{64}$/;
const bytes=body=>Uint8Array.from(atob(body),c=>c.charCodeAt(0));
const decoder=new TextDecoder("utf-8",{fatal:true});
const chunkSize=1800;
const maxParts=256;
// Keep the byte ceiling of two almost complete snapshots. A stalled
// transfer occupies only its received fragments, not a whole slot.
const partialParts=2*(maxParts-1);
const partialTransfers=32;
export const controlLimit=144;

// Scope partial transfers to one verified dialog. The digest covers the exact
// UTF-8 bytes, including any code point that crosses a native chunk boundary.
export function snapshots(recipient,{cloud=false}={}) {
  const kind=cloud?28:24, prefix=cloud?"doc":"grp";
  const domain=cloud?"xveil.replication.cloud-document.v1":"xveil.replication.group-snapshot.v1";
  const transfers=new Map();
  return frame=>{
    try {
      if(![kind,kind+1].includes(frame.t) || typeof frame.b!=="string" || frame.b.length>3200) return;
      const part=frame.t===kind+1 ? JSON.parse(frame.b) : null;
      const tid=frame.t===kind+1 ? part.tid : frame.fid;
      if(typeof tid!=="string" || tid.length!==198) return;
      const [tag,id,digest,dst]=tid.split(":");
      if(tag!==prefix || !hash.test(id) || !hash.test(digest) || !hash.test(dst) || dst!==recipient) return;
      let payload;
      if(frame.t===kind){
        payload=utf8ToBytes(frame.b);
        if(payload.length>chunkSize) return;
      } else {
        const {i,n,d,a}=part;
        if(!Number.isInteger(n) || n<2 || n>maxParts || !Number.isInteger(i) ||
           i<0 || i>=n || frame.fid!==prefix+"c:"+tid+":"+i || (a!==undefined && a!==1) ||
           typeof d!=="string" || d.length>2400) return;
        const slice=bytes(d);
        if(!slice.length || slice.length>chunkSize || (i<n-1 && slice.length!==chunkSize)) return;
        const now=performance.now();
        let retained=0;
        for(const [key,value] of transfers){
          if(now-value.start>90000) transfers.delete(key);
          else retained+=value.parts.size;
        }
        const item=transfers.get(tid) ?? {start:now,n,a,parts:new Map()};
        if(item.n!==n || item.a!==a) return;
        if(item.parts.has(i)){
          const previous=item.parts.get(i);
          if(previous.length!==slice.length || previous.some((b,j)=>b!==slice[j])) transfers.delete(tid);
          return;
        }
        item.parts.set(i,slice);
        transfers.delete(tid);
        if(item.parts.size!==n){
          // Map order tracks the last NEW fragment. A replay cannot
          // extend the deadline or protect an idle entry from eviction.
          transfers.set(tid,item);
          retained++;
          for(const [key,value] of transfers){
            if(transfers.size<=partialTransfers && retained<=partialParts) break;
            transfers.delete(key);
            retained-=value.parts.size;
          }
          return;
        }
        payload=new Uint8Array((n-1)*chunkSize+item.parts.get(n-1).length);
        for(const [index,data] of item.parts) payload.set(data,index*chunkSize);
      }
      const sum=sha256.create().update(utf8ToBytes(domain+"\0"+id+"\0")).update(payload).digest();
      if(bytesToHex(sum)!==digest) return;
      const bundle=JSON.parse(decoder.decode(payload));
      if(cloud) {
        if(bundle?.v!==2 || bundle.root?.did!==id) return;
        if(payload.length<=96000) return bundle;
        // Only the owner-signed access chain can be processed above the
        // content limit. Never display or acknowledge a truncated document.
        return withdrawalProof(bundle,recipient);
      }
      if(!Array.isArray(bundle?.c) || !Array.isArray(bundle.g)) return;
      if(bundle.m?.gid===id && !("mid" in bundle) && !("mh" in bundle)) return bundle;
      if(!("m" in bundle) && bundle.mid===id && /^[0-9a-f]{32}$/.test(bundle.mh) &&
          !bundle.c.length && (bundle.g.length || bundle.p?.length || bundle.r?.length)) return bundle;
    } catch { return; }
  };
}

// A later re-grant cannot rehabilitate an earlier invitation. Keep the
// prefix ending at the last withdrawal, subject to full signature, chain
// and held-prefix verification by the worker and document store.
export function withdrawalProof(frame,recipient){
  if(frame?.v!==2 || !Array.isArray(frame.controls)) return;
  const end=frame.controls.findLastIndex(c=>c?.op==="revoke" && c.target===recipient);
  if(end<0 || end>=128) return;
  return {v:2,kind:"snapshot",root:frame.root,controls:frame.controls.slice(0,end+1),
    operations:[],envelopes:[],payloads:[]};
}

// Only the immutable public profile signed by the direct contact is exposed.
// Never treat the transport digest as authorization to render rows or join.
export function spaceRoot(m,peer,authorized) {
  try {
    if(m?.v!==3 || m.kind!=="xveil.space" || !hash.test(m.gid) ||
       m.owner!==peer || m.alg!=="ed25519" || !Number.isSafeInteger(m.ts) ||
       typeof m.name!=="string" || !m.name.trim() || m.name.length>160 ||
       typeof m.desc!=="string" || m.desc.length>4096 ||
       !["public","private","secret"].includes(m.visibility) ||
       typeof m.discoverable!=="boolean" || (m.visibility==="secret" && m.discoverable) ||
       typeof m.gpk!=="string" || m.gpk.length!==44 ||
       typeof m.msig!=="string" || m.msig.length!==88) return;
    const pk=bytes(m.gpk), sig=bytes(m.msig);
    if(pk.length!==32 || sig.length!==64 || !authorized(peer,pk)) return;
    const root={v:3,kind:m.kind,gid:m.gid,owner:m.owner,gpk:m.gpk,name:m.name,ts:m.ts,alg:m.alg,desc:m.desc};
    for(const key of ["avatar","cover"]) if(key in m){
      if(typeof m[key]!=="string" || m[key].length>512) return;
      root[key]=m[key];
    }
    root.visibility=m.visibility;
    root.discoverable=m.discoverable;
    if(Object.keys(m).length!==Object.keys(root).length+1) return;
    if(!ed25519.verify(sig,utf8ToBytes(JSON.stringify(root)),pk,{zip215:false})) return;
    return {...root,msig:m.msig};
  } catch { return; }
}

function memberVerifier(signer,docs={},viewer){
    const verified=new Set();
    return (author,pk,msg,sig)=>{
      if(!hash.test(author) || pk.length!==32 || sig.length!==64) return false;
      const id=author+":"+bytesToHex(pk);
      if(!verified.has(id)){
        const local=author===viewer && signer?.pk?.length===32 && pk.every((b,i)=>signer.pk[i]===b);
        if(!local && !signer?.member(author,pk,bytes(docs[author]??""))) return false;
        verified.add(id);
      }
      return ed25519.verify(sig,msg,pk,{zip215:false});
    };
}

// Verify owner controls and member checkpoints through the same deterministic fold
// as xVeil. Do not silently drop unsupported signers or incomplete entries.
// With no `viewer` this answers "which channels exist", as it always did.
// With a `viewer` it answers "which may THIS member see", so a role change or a
// removal changes the answer. The id is passed through as given: the shared policy
// refuses a malformed one rather than falling back to the unfiltered list.
export function signedChannels(m,c,authorized,viewer,signer,docs) {
  const result = channelAccess(m,c,authorized,viewer,signer,docs);
  return Array.isArray(result) ? result : undefined;
}

export function channelAccess(m,c,authorized,viewer,signer,docs) {
  if(!Array.isArray(c) || !c.length || c.length>controlLimit || !globalThis.xveilFold) return;
  try {
    globalThis.xveilVerifyEntry=(pk,msg,sig)=>
      pk.length===32 && sig.length===64 && authorized(m.owner,pk) &&
      ed25519.verify(sig,msg,pk,{zip215:false});
    globalThis.xveilVerifyMember=memberVerifier(signer,docs,viewer);
    const data=JSON.stringify({m,c});
    // The viewer-aware form is a SEPARATE export: an optional Dart parameter does
    // not survive toJS, so passing a second argument to xveilFold was silently
    // dropped and every viewer got the unfiltered list.
    const result=viewer===undefined
      ? globalThis.xveilFold(data)
      : (globalThis.xveilFoldFor && globalThis.xveilFoldFor(data,String(viewer)));
    if (result === "removed") return result;
    if(result) return JSON.parse(result);
  } catch { return; }
  finally { delete globalThis.xveilVerifyEntry; delete globalThis.xveilVerifyMember; }
}

// Called only inside the serialized, authenticated dialog queue. Unwrap the
// epoch in the worker, then discard it. Only ciphertext enters the journal.
export async function readChannel({m,c,g,ke,cke,own=[],docs={},p,received,r,pc,pr},me,authorized,open,signer,draft) {
  if(!globalThis.xveilRead || !open || !Array.isArray(g)) return;
  try {
    globalThis.xveilVerifyEntry=(pk,msg,sig)=>
      pk.length===32 && sig.length===64 && authorized(m.owner,pk) &&
      ed25519.verify(sig,msg,pk,{zip215:false});
    globalThis.xveilVerifyOwn=(pk,msg,sig)=>pk.length===32 && sig.length===64 &&
      pk.every((b,i)=>signer.pk[i]===b) && ed25519.verify(sig,msg,pk,{zip215:false});
    globalThis.xveilVerifyMember=memberVerifier(signer,docs,me);
    globalThis.xveilSignPublicReaction=data=>signer.signPublicReaction(data);
    globalThis.xveilSignReaction=data=>signer.signReaction(data);
    globalThis.xveilVerifyProjection=(pk,msg,sig)=>pk.length===32 && sig.length===64 &&
      ed25519.verify(sig,msg,pk,{zip215:false});
    globalThis.xveilSignPublicComment=data=>signer.signPublicComment(data);
    globalThis.xveilSignChannelControl=data=>signer.signChannelControl(data);
    globalThis.xveilSignPost=data=>signer.signPost(data);
    globalThis.xveilSignRow=data=>signer.sign(data);
    const pk=signer && btoa(String.fromCharCode(...signer.pk));
    const result=await globalThis.xveilRead(JSON.stringify({m,c,g,ke,cke,me,own,pk,draft,p,received,r,pc,pr}),(blob,issuer)=>{
      const raw=issuer===undefined || issuer===m.owner ? open(blob) :
        signer?.openChannel?.(issuer,blob,bytes(docs[issuer]??""));
      if(!raw) throw Error("epoch");
      return raw;
    });
    if(result) return JSON.parse(result);
  } catch { return; }
  finally {
    delete globalThis.xveilVerifyEntry;
    delete globalThis.xveilVerifyMember;
    delete globalThis.xveilVerifyOwn;
    delete globalThis.xveilSignPublicReaction;
    delete globalThis.xveilSignReaction;
    delete globalThis.xveilSignChannelControl;
    delete globalThis.xveilSignPost;
    delete globalThis.xveilVerifyProjection;
    delete globalThis.xveilSignPublicComment;
    delete globalThis.xveilSignRow;
  }
}

export function groupFrames(bundle,peer,cloud=false,transferAck=cloud){
  const tag=cloud?"doc":"grp", domain=cloud?"cloud-document":"group-snapshot";
  const b=JSON.stringify(bundle), payload=utf8ToBytes(b), id=cloud?bundle.root.did:bundle.m?.gid??bundle.mid;
  const sum=sha256.create().update(utf8ToBytes("xveil.replication."+domain+".v1\0"+id+"\0")).update(payload).digest();
  const tid=tag+":"+id+":"+bytesToHex(sum)+":"+peer;
  const n=Math.ceil(payload.length/chunkSize);
  if(n>maxParts) throw Error("snapshot size");
  if(n===1) return [{t:cloud?28:24,b,fid:tid}];
  return Array.from({length:n},(_,i)=>{
    const d=btoa(String.fromCharCode(...payload.subarray(i*chunkSize,(i+1)*chunkSize)));
    return {t:cloud?29:25,b:JSON.stringify({tid,i,n,d,...(transferAck?{a:1}:{})}),fid:tag+"c:"+tid+":"+i};
  });
}

// Match GroupService.manifestHash against the canonical, already verified
// manifest. This is only a reference. readChannel still verifies each row.
export function extendChannel(entry,bundle){
  if(!entry?.ke || !entry.c.length || bundle.c.length || (!bundle.g.length && !bundle.p?.length && !bundle.r?.length && !bundle.channelControl) || bundle.g.length>32) return;
  if(bundle.m){
    if(bundle.mid!==undefined || bundle.mh!==undefined ||
       JSON.stringify(bundle.m)!==JSON.stringify(entry.m)) return;
  } else if(entry.m.gid!==bundle.mid ||
      bundle.mh!==bytesToHex(sha256(utf8ToBytes(JSON.stringify(entry.m)))).slice(0,32)) return;
  const g=entry.g.slice();
  // Sequence numbers span private and ordinary channels. The verified
  // Dart fold checks the signed predecessor separately for each chain.
  const scoped=entry.c.some(e=>e.channelControl);
  for(const row of bundle.g){
    if(row?.gid!==entry.m.gid || !hash.test(row.author) ||
       !Number.isSafeInteger(row.seq) || row.seq<0 || (!scoped && row.seq>g.length+(entry.own?.length??0)) ||
       row.seq>=32 || (row.v!==2 && row.v!==3)) return;
    const author=g.filter(r=>r.author===row.author);
    const chain=author.filter(r=>r.apk===row.apk);
    const prior=chain.find(r=>r.seq===row.seq);
    if(prior) {
      if(JSON.stringify(prior)!==JSON.stringify(row)) return;
    } else {
      const highest=Math.max(-1,...author.map(r=>r.seq),
        ...(entry.own??[]).filter(r=>r.author===row.author).map(r=>r.seq));
      if(!scoped && (row.seq>highest+1 || row.seq<=(chain.at(-1)?.seq??-1))) return;
      const next=scoped ? chain.find(r=>r.seq>row.seq) : undefined;
      if(next) g.splice(g.indexOf(next),0,row);
      else g.push(row);
    }
  }
  return {...entry,g,docs:bundle.docs??entry.docs};
}

// Call only from the serialized worker queue. The device signer must be
// authorized by the contact we actually authenticated, even after reload.
export async function readNote(frame,peer,me,authorized,open,signer,draft,local,create,access){
  try{
    globalThis.xveilVerifyEntry=(pk,msg,sig)=>pk.length===32 && sig.length===64 &&
      authorized(peer,pk) && ed25519.verify(sig,msg,pk,{zip215:false});
    globalThis.xveilVerifyOwn=(pk,msg,sig)=>pk.length===32 && sig.length===64 &&
      (pk.every((b,i)=>signer.pk[i]===b) || signer.sibling?.(pk)===true) &&
      ed25519.verify(sig,msg,pk,{zip215:false});
    globalThis.xveilSignRow=data=>signer.signNote(data);
    if(create || access){
      globalThis.xveilSignOwner=data=>signer.signOwner(data);
      globalThis.xveilSealDocument=(id,data)=>signer.sealDocument(id,data);
      globalThis.xveilKeepDocument=(id,data)=>signer.localDocument(id,data,true);
    }
    const unlock=local ? ()=>signer.localDocument(frame.root.did,bytes(local),false) : open;
    const pk=signer?.pk && btoa(String.fromCharCode(...signer.pk));
    const result=await globalThis.xveilCloud(JSON.stringify({frame,me,peer,pk,draft,owned:!!local,create,access}),unlock);
    if(result) return JSON.parse(result);
  }catch{return;}
  finally{
    delete globalThis.xveilVerifyEntry;delete globalThis.xveilVerifyOwn;delete globalThis.xveilSignRow;
    delete globalThis.xveilSignOwner;delete globalThis.xveilSealDocument;delete globalThis.xveilKeepDocument;
  }
}
