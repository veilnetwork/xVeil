import { chatArchive } from "./chat-archive.js";
import { sharedNotes } from "./notes.js";
import { controlLimit, extendChannel, groupFrames, snapshots, spaceRoot, readChannel, channelAccess, signedChannels } from "./spaces.js";
import { catalog } from "./media.js";
import { parseRtc, rtcKind } from "./rtc-wire.js";
import { content } from "./content.js";
import { groupPullScope, requestGroupContent } from "./group-content.js";
import { outgoing, receiver, fileProbes } from "./files.js";
// WireEnvelope v1 subset. The caller commits the snapshot before flushing
// the staged ciphertext (including delivery receipts) or UI events.
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/;
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", {fatal:true});

const validReaction = value => typeof value === "string" &&
  (value === "" || (encoder.encode(value).length <= 64 &&
  !/[\p{Cc}\p{Bidi_Control}]/u.test(value) &&
  /[\p{Extended_Pictographic}\p{Regional_Indicator}\u20e3]/u.test(value) &&
  [...new Intl.Segmenter(undefined,{granularity:"grapheme"}).segment(value)].length === 1));

export function conversation(peer, send, notify, saved = {}, history, recipient, authorized, open, signer) {
  const {lines = [], seen: ids = [], pending: request, invitation: offer} = saved;
  let requestFrame = saved.requestFrame;
  let pending = request, invitation = offer, accepted = saved.accepted === true;
  const seen = new Set(ids);
  const receiveFile = receiver();
  const probes=fileProbes(lines,write,notify);
  const snapshot=snapshots(recipient);
  const documents=saved.documents??[];
  const archive = chatArchive(saved, history, notify);
  const canWriteChannel=signer?.canWriteChannel ?? signer?.canWrite;
  const localKey=signer?.pk && btoa(String.fromCharCode(...signer.pk));
  const localRow=row=>row?.author===recipient && (!localKey || row.apk===localKey);
  const roots=[];
  // Share spare inline storage with signed histories without evicting
  // existing attachments or increasing the maximum checkpoint size.
  // Reserve 48 kB each for documents and spaces. Hybrid key envelopes
  // alone can occupy most of one reservation, so both may borrow unused
  // inline capacity. Never consume the other class's guaranteed space.
  const historyBudget=576000, reserve=48000;
  const occupied=rows=>Math.max(reserve,encoder.encode(JSON.stringify(rows)).length);
  const remaining=()=>historyBudget-lines.reduce((n,line)=>n+(line.data?.length??0),0);
  const spaceRoom=()=>Math.min(384000,remaining()-occupied(documents));
  const documentRoom=()=>Math.min(384000,remaining()-occupied(roots));
  const notes=sharedNotes(documents,peer,recipient,authorized,signer?.openCloud,write,notify,signer,documentRoom);
  const previews=new Map();
  function receipt(frame) {
    if(frame.t===24) write({t:5,b:"",i:frame.fid});
    else {
      const part=JSON.parse(frame.b);
      if(part.a===1) write({t:5,b:"",i:"grpa:"+part.tid});
    }
  }
  // Opening a preview is not sufficient. A full snapshot can also contain
  // unsupported sidecars, ignored echoes or a different key envelope. Even
  // on a retry, require all signed rows to match what the journal retains.
  function projectionsMatch(bundle,held){
    return ["pc","pr"].every(k=>bundle[k]===undefined ||
      (Array.isArray(bundle[k]) && bundle[k].length<=(k==="pc"?32:128) &&
        bundle[k].every(row=>held[k]?.some(item=>JSON.stringify(row)===JSON.stringify(item)))));
  }
  function grantsMatch(bundle,held){
    if(bundle.cke===undefined) return true;
    if(!Array.isArray(bundle.cke) || bundle.cke.length>controlLimit) return false;
    const saved=new Set(held?.cke?.map(row=>JSON.stringify(row)));
    return bundle.cke.every(key=>saved.has(JSON.stringify(key)));
  }
  function reactionsMatch(bundle,held){
    if(bundle.r===undefined) return true;
    const saved=new Set(held.r?.map(row=>JSON.stringify(row)));
    return Array.isArray(bundle.r) && bundle.r.length<=256 && bundle.r.every(row=>saved.has(JSON.stringify(row)));
  }
  function retainedReactions(rows,view){
    const keep=view?.keepReactions;
    if(!Array.isArray(keep) || !keep.length || keep.length>128 ||
       keep.some((i,n)=>!Number.isInteger(i) || i<0 || i>=rows.length || (n && i<=keep[n-1]))) return;
    return keep.map(i=>rows[i]);
  }
  function postsMatch(bundle,held){
    return bundle.p===undefined || (Array.isArray(bundle.p) && bundle.p.length<=32 &&
      bundle.p.every(row=>Number.isInteger(row?.seq) &&
        held.p?.some(r=>JSON.stringify(r)===JSON.stringify(row))));
  }
  function confirmSnapshot(frame,bundle,held,covered){
    if(!held?.ke || !Object.keys(bundle).every(k=>
        ["m","c","g","p","ke","cke","docs","r","pc","pr","ov","tx","rcpt"].includes(k)) ||
        !grantsMatch(bundle,held) ||
        !projectionsMatch(bundle,held) ||
        !bundle.c.every(row=>held.c.some(e=>JSON.stringify(e)===JSON.stringify(row))) ||
        (bundle.ke!==undefined && JSON.stringify(bundle.ke)!==JSON.stringify(held.ke))) return;
    if(bundle.docs!==undefined){
      if(!bundle.docs || typeof bundle.docs!=="object" || Array.isArray(bundle.docs)) return;
      for(const [id,doc] of Object.entries(bundle.docs)){
        if(typeof doc!=="string") return;
        // The sender can echo the document supplied with our own reply.
        // Match it against the local credential, never import it as a grant.
        if(id===recipient){
          const local=signer?.document?.();
          if(!local?.length || doc!==btoa(String.fromCharCode(...local))) return;
        } else if(held.docs?.[id]!==doc) return;
      }
    }
    if(!postsMatch(bundle,held) || (!covered && !reactionsMatch(bundle,held))) return;
    const saved=new Set([...held.g,...held.own].map(row=>JSON.stringify(row)));
    if(bundle.g.every(row=>saved.has(JSON.stringify(row)))) receipt(frame);
  }
  async function remember(bundle,local=[],restoring=false,frame,deltaOnly=false){
    let {m,c,g,ke,docs}=bundle;
    const root=spaceRoot(m,peer,authorized);
    if(!root) return false;
    const existing=roots.find(entry=>entry.m.gid===root.gid);
    if(existing && (existing.m.msig!==root.msig || !Array.isArray(c) || c.length>controlLimit)) return false;
    // Checkpoints signed by another member may have arrived directly and
    // be absent from the owner's snapshot. They must never block expulsion.
    const ownerRows=rows=>rows.filter(e=>e?.author===peer).sort((a,b)=>a.seq-b.seq);
    const previous=ownerRows(existing?.c??[]);
    const current=ownerRows(Array.isArray(c)?c:[]);
    if(previous.some((e,i)=>e.sig!==current[i]?.sig)) return false;
    const proofs={...docs,...existing?.docs};
    const withdrawal=current.length>previous.length &&
      channelAccess(root,current,authorized,recipient,signer,proofs)==="removed";
    if(withdrawal) c=current;
    else if(existing){
      const seen=new Set(existing.c.map(row=>JSON.stringify(row)));
      c=[...existing.c,...c.filter(row=>!seen.has(JSON.stringify(row)))];
    }
    if(!existing && roots.length>=16) return false;
    const candidate={m:root,c:[],own:existing?.own??local};
    const fits=()=>encoder.encode(JSON.stringify([...roots.filter(r=>r!==existing),candidate])).length<=spaceRoom();
    if(Array.isArray(c) && c.length<=controlLimit){
      candidate.c=c;
      const access=channelAccess(root,c,authorized,recipient,signer,proofs);
      if(access==="removed"){
        // Retain only the signed control prefix. Never let a stale grant
        // restore a cached view, local writes or pending media access.
        const removed={m:root,c,own:[]};
        if(!existing && !restoring) return false;
        if(!restoring && !withdrawal && existing.c.length===c.length) return false;
        if(encoder.encode(JSON.stringify([...roots.filter(r=>r!==existing),removed])).length>spaceRoom())
          throw Error("cannot persist membership change");
        if(existing) roots[roots.indexOf(existing)]=removed;
        else roots.push(removed);
        previews.delete(root.gid);
        return true;
      }
      if(!fits() || !access) candidate.c=[];
    }
    if(!fits() || (existing && !candidate.c.length)) return false;
    // A native follow-up may omit a key already delivered. The signed
    // prefix was checked above. Role changes and message removals preserve the key and
    // membership. Reverify the envelope and rows against the new policy.
    if(existing && candidate.c.slice(existing.c.length).every(e=>e.op==="setRole" || e.op==="checkpoint" ||
        (["createChannel","updateChannel"].includes(e.op) && (e.channel || e.channelControl)) ||
        (e.op==="moderate" && ["deleteMessage","deletePost"].includes(e.moderationAction?.kind)))){
      if(ke===undefined) ke=existing.ke;
      if(!g?.length && (candidate.c.length>existing.c.length || bundle.cke?.length || bundle.p?.length || bundle.r?.length || bundle.pr?.length)) g=existing.g;
    }
    const bounded=Array.isArray(bundle.r) && bundle.r.length<=256;
    let covered=bundle.r===undefined || (bounded && !bundle.r.length);
    let messages;
    if(candidate.c.length && Array.isArray(g) && g.length<=32 && Array.isArray(ke) && ke.length===1){
      // An owner can echo our rows. Keep only the locally committed copy,
      // never import a new chain for this author from a remote snapshot.
      if(g.some(row=>localRow(row) && (!Number.isSafeInteger(row.seq) ||
          !row.sig || !candidate.own.some(r=>r.seq===row.seq && r.sig===row.sig)))) return false;
      g=g.filter(row=>!localRow(row));
      const members={};
      const incoming=Array.isArray(bundle.p) && bundle.p.length<=32 ? bundle.p : [];
      const heldReactions=JSON.stringify(existing?.ke)===JSON.stringify(ke) ? existing?.r??[] : [];
      const incomingReactions=bounded ? bundle.r : [];
      for(const row of [...g,...heldReactions,...incomingReactions,...c.filter(e=>e.op==="checkpoint" || e.channel || e.channelControl),...existing?.p??[],...incoming]){
        const id=row?.author;
        if(!/^[a-f0-9]{64}$/.test(id)) continue;
        if(id===peer || id===recipient) continue;
        const proof=existing?.docs?.[id]??docs?.[id];
        if(typeof proof==="string") members[id]=proof;
      }
      // Keep the owner's accompanying document as opaque receipt data.
      // Owner authentication always comes from the established direct chat.
      const ownerDoc=docs?.[peer]??existing?.docs?.[peer];
      if(typeof ownerDoc==="string" && ownerDoc.length<=43692 &&
          /^[A-Za-z0-9+/]+={0,2}$/.test(ownerDoc)) members[peer]=ownerDoc;
      if(Object.keys(members).length) candidate.docs=members;
      candidate.g=g;
      candidate.ke=ke;
      // Retain sealed channel grants only. Dart authenticates the union
      // against the signed controls on every read, including after reload.
      const priorKeys=existing?.cke??[];
      const incomingKeys=Array.isArray(bundle.cke) && bundle.cke.length<=controlLimit ? bundle.cke : [];
      const grants=new Map(priorKeys.map(k=>[JSON.stringify(k),k]));
      for(const k of incomingKeys) grants.set(JSON.stringify(k),k);
      if(grants.size) candidate.cke=[...grants.values()];
      const read=()=>fits() && readChannel({...candidate,ke:ke[0]},recipient,authorized,open,signer);
      const old=existing?.p??[];
      const posts=old.slice(),received=existing?.received?.slice()??[];
      // Never import receipt times from the wire. Retain the signed prefix,
      // including tombstones, across retries and partial snapshots.
      for(const [index,row] of incoming.entries()){
        if(!/^[a-f0-9]{64}$/.test(row?.author) || !Number.isInteger(row.seq) ||
           row.seq<0 || row.seq>=32 || posts.some(r=>r.author===row.author && r.seq===row.seq)) continue;
        posts.push(row);
        received.push(restoring ? bundle.received?.[index] : Date.now());
      }
      if(posts.length) Object.assign(candidate,{p:posts,received});
      messages=await read();
      if(!messages && grants.size>priorKeys.length && !restoring){
        // A bad grant cannot shadow a valid rotation or evict existing grants.
        if(priorKeys.length) candidate.cke=priorKeys;
        else delete candidate.cke;
        messages=await read();
      }
      if(!messages && posts.length){
        // Unsupported or corrupt publications cannot take down the chat.
        delete candidate.p;delete candidate.received;
        if(old.length && JSON.stringify(existing.ke)===JSON.stringify(ke)){
          candidate.p=old;candidate.received=existing.received;
        }
        messages=await read();
        if(!messages){delete candidate.p;delete candidate.received;}
      }
      // Public copies are independently signed and matched to the decrypted
      // messages in the worker. Never turn an echo into a new local consent.
      const saved=existing?.pc??[];
      const incomingPc=Array.isArray(bundle.pc) && bundle.pc.length<=32 ? bundle.pc : [];
      if(messages && (saved.length || incomingPc.length)){
        const merged=new Map(saved.map(row=>[JSON.stringify(row),row]));
        for(const row of incomingPc){
          if(!restoring && row?.author===recipient && row?.authorPublicKey===localKey) continue;
          merged.set(JSON.stringify(row),row);
        }
        candidate.pc=[...merged.values()];
        let checked=candidate.pc.length<=32 && await read();
        if(!checked && saved.length){
          candidate.pc=saved;
          checked=await read();
          if(!checked && existing.c.length===c.length) return false;
        }
        if(checked) messages=checked;
        else delete candidate.pc;
      }
      if(messages && (heldReactions.length || incomingReactions.length)){
        // Keep removal rows across partial snapshots. A forged reaction
        // cannot evict a valid log or hide otherwise readable messages.
        const merged=new Map(heldReactions.map(r=>[JSON.stringify(r),r]));
        for(const row of incomingReactions) merged.set(JSON.stringify(row),row);
        // Authenticate the bounded union before enforcing the journal size.
        // Only a fully verified fold can acknowledge superseded operations.
        const rows=[...merged.values()];
        const prior=heldReactions.length ? existing?.pr : undefined;
        const copies=new Map((prior??[]).map(r=>[JSON.stringify(r),r]));
        if(Array.isArray(bundle.pr) && bundle.pr.length<=128){
          for(const row of bundle.pr){
            if(!restoring && row?.author===recipient && row?.authorPublicKey===localKey) continue;
            copies.set(JSON.stringify(row),row);
          }
        }
        if(copies.size) candidate.pr=[...copies.values()];
        let verified=await readChannel({...candidate,ke:ke[0],r:rows},recipient,authorized,open,signer);
        candidate.r=retainedReactions(rows,verified);
        if(!candidate.r || !fits()) verified=undefined;
        if(verified && bounded) covered=true;
        if(!verified && heldReactions.length){
          candidate.r=heldReactions;
          candidate.pr=prior;
          verified=await read();
          // Under unchanged controls never displace a saved removal just
          // to fit another incoming row. Otherwise replay could revive it.
          if(!verified && existing.c.length===c.length) return false;
        }
        if(verified) messages=verified;
        else {delete candidate.r;delete candidate.pr;}
      }
      if(!messages){delete candidate.g;delete candidate.ke;delete candidate.cke;delete candidate.docs;}
    }
    if(candidate.own.length && !messages){
      if(!existing || c.length===existing.c.length) return false;
      // A newer signed policy supersedes prior write access even if the
      // new epoch cannot be opened. Preserve our chain but hide the preview.
      delete candidate.g;
      delete candidate.ke;
    }
    if(existing && existing.c.length===c.length &&
       (!messages || (!deltaOnly && (candidate.cke?.length??0)<=(existing.cke?.length??0) && g.length<=(existing.g?.length??-1) && (candidate.p?.length??0)<=(existing.p?.length??0) && projectionsMatch(candidate,existing) && JSON.stringify(candidate.r)===JSON.stringify(existing.r)) ||
        existing.g?.some(row=>!g.some(r=>r.author===row.author && r.seq===row.seq && r.sig===row.sig)))){
      if(frame && messages) confirmSnapshot(frame,bundle,existing,covered && reactionsMatch(candidate,existing));
      return false;
    }
    // A routed delta must commit atomically. Do not change the in-memory
    // view if a failed publication would suppress the journal transaction.
    if(deltaOnly && (!messages || !postsMatch(bundle,candidate) || !projectionsMatch(bundle,candidate) || !covered)) return false;
    if(restoring && (candidate.c.length!==c.length || (g?.length && !messages))) return false;
    if(existing) roots[roots.indexOf(existing)]=candidate;
    else roots.push(candidate);
    previews.set(root.gid,messages??[]);
    if(frame && messages) confirmSnapshot(frame,bundle,candidate,covered);
    return true;
  }
  function channelOnly(bundle){
    return bundle.c.length===1 && ["createChannel","updateChannel"].includes(bundle.c[0]?.op) &&
      (bundle.c[0]?.channel?.v===1 || bundle.c[0]?.channelControl?.v===1) && bundle.g.length===0 && !bundle.ke && !bundle.p &&
      (bundle.r===undefined || (Array.isArray(bundle.r) && bundle.r.length===0));
  }
  async function applyDelta(bundle){
    const gid=bundle.mid??bundle.m.gid;
    const held=roots.find(r=>r.m.gid===gid);
    if(bundle.c.length && !channelOnly(bundle) && (!bundle.p?.length || bundle.c.length>32 ||
       !bundle.c.every(e=>e?.op==="checkpoint"))) return;
    const candidate=extendChannel(held,{...bundle,c:[],channelControl:channelOnly(bundle)});
    if(!candidate || bundle.g.some(localRow) || !previews.has(gid)) return;
    if(bundle.p!==undefined && (!Array.isArray(bundle.p) || bundle.p.length>32 ||
       bundle.p.some(row=>!row?.author))) return;
    candidate.c=held.c.slice();
    for(const entry of bundle.c){
      if(!candidate.c.some(e=>JSON.stringify(e)===JSON.stringify(entry))) candidate.c.push(entry);
    }
    if(bundle.cke!==undefined) candidate.cke=bundle.cke;
    const changed=bundle.cke!==undefined || candidate.c.length>held.c.length ||
      candidate.g.length>held.g.length || !postsMatch(bundle,held) || !projectionsMatch(bundle,held) || !reactionsMatch(bundle,held);
    candidate.pc=bundle.pc;
    candidate.pr=bundle.pr;
    candidate.r=bundle.r;
    candidate.p=bundle.p;
    if(changed){
      if(!await remember(candidate,[],false,undefined,true)) return;
      showRoots();
    } else if(!previews.get(gid)?.messages ||
        !spaceRoot(held.m,peer,authorized) ||
        !await readChannel({...held,ke:held.ke[0]},recipient,authorized,open,signer)) return;
    return changed;
  }
  async function delta(bundle,frame){
    const gid=bundle.mid??bundle.m.gid;
    const local=roots.some(r=>r.m.gid===gid);
    if(bundle.pr!==undefined && (!Array.isArray(bundle.pr) || bundle.pr.length>128 ||
        (!local && !bundle.pr.every(row=>row?.author===peer)))) return false;
    if(bundle.pc!==undefined && (!Array.isArray(bundle.pc) || bundle.pc.length>32 ||
        (!local && !bundle.pc.every(row=>row?.author===peer)))) return false;
    if(bundle.r!==undefined && (!Array.isArray(bundle.r) || bundle.r.length>256 ||
        (!local && !bundle.r.every(row=>row?.author===peer)))) return false;
    if(!local && (!bundle.c.every(row=>row?.author===peer) || !bundle.g.every(row=>row?.author===peer) ||
        (bundle.p!==undefined && (!Array.isArray(bundle.p) || !bundle.p.every(row=>row?.author===peer))))) return false;
    const changed=local ? await applyDelta(bundle) : await signer?.route?.(peer,gid,bundle);
    if(changed===undefined) return false;
    // A receipt applies to the whole transfer, including any non-message
    // records. Only acknowledge the supported, fully committed subset.
    const committed=roots.find(r=>r.m.gid===gid);
    const granted=!local && bundle.cke!==undefined ? changed?.granted===true : grantsMatch(bundle,committed);
    if(granted &&
        Object.keys(bundle).every(k=>["m","mid","mh","c","g","p","docs","ov","rcpt","r","pc","pr","cke"].includes(k))){
      receipt(frame);
    }
    return local && changed;
  }
  function reactionChannel(view,request){
    if(request?.kind!=="message") return;
    const item=view?.messages?.find(m=>m.id===request.target);
    return item?.protected ? item.channel : undefined;
  }
  function audienceFor(view,channel){
    return view?.restrictedTargets?.[channel] ?? view?.targets;
  }
  function canReach(view,channel){
    const targets=audienceFor(view,channel);
    return canWriteChannel && Array.isArray(targets) && targets.includes(peer) &&
      targets.every(id=>id===peer || signer.available(id));
  }
  // The UI can select a verified grant, never supply a new one.
  function referenceScope(gid,channelId,channelEpoch) {
    if(typeof gid!=="string" || !/^[0-9a-f]{64}$/.test(gid)) return null;
    if(channelId==null && channelEpoch==null) return gid;
    if(typeof channelId!=="string" || !/^[0-9a-f]{64}$/.test(channelId) ||
       !Number.isSafeInteger(channelEpoch) || channelEpoch<=0) return null;
    return gid+"/"+channelId+"/"+channelEpoch;
  }
  function showRoots(){
    if(!roots.length) return;
    refWhere.clear();
    const visible=roots.filter(e=>previews.has(e.m.gid)).map(({m,c,docs})=>{
      const view=previews.get(m.gid);
      // Reference content ids seen in VERIFIED channel rows. Only these are gated by
      // the pull scope below; a direct-message offer is not in this set and keeps its
      // existing behaviour.
      for(const a of [...(view?.messages??[]).map(row=>row.attachment),
          ...(view?.posts??[]).flatMap(post=>post.media),
          ...(view?.posts??[]).flatMap(post=>(post.comments??[]).map(c=>c.attachment))]){
        if(a?.reference && typeof a.cid==="string") {
          groupRefs.add(a.cid);
          const scope=referenceScope(m.gid,a.channelId,a.channelEpoch);
          if(!scope) continue;
          if(!refWhere.has(a.cid)) refWhere.set(a.cid,new Set());
          refWhere.get(a.cid).add(scope);
        }
      }
      const writable=view?.write?.filter(id=>canReach(view,id));
      return {
        gid:m.gid,name:m.name,desc:m.desc,
        channels:[...(signedChannels(m,c,authorized,recipient,signer,docs)??[]),...(view?.protectedChannels??[])],
        messages:view?.messages??[],posts:view?.posts??[],
        audience:view?.audience,tooLarge:view?.tooLarge,
        // Missing transport sessions are temporary. Keep the editor open
        // while the verified rights and audience are unchanged.
        rights:{write:view?.write,comment:view?.comment,publish:view?.publish,removePost:view?.removePost},
        manageChannels:signer?.canWrite && canReach(view) ? view.manageChannels : undefined,
        react:!!(view?.react && canReach(view)),
        protectedReact:view?.react ? Object.keys(view.restrictedTargets??{}).filter(id=>canReach(view,id)) : [],
        comment:!!(view?.comment && canReach(view)),
        removePost:!!(signer?.canWrite && view?.removePost && canReach(view)),
        publish:!!(signer?.canWrite && view?.publish && canReach(view)),public:view?.public,
        write:writable?.length ? writable : undefined,
        missing:canWriteChannel ? view?.targets?.filter(id=>id!==peer && !signer.available(id)) : undefined,
      };
    });
    for(const [cid,scope] of requestedGroups) {
      if(!refWhere.get(cid)?.has(scope)) {
        if(transfer.progress()?.id===cid) transfer.cancelScoped();
        pullScope.close(peer,cid);
        requestedGroups.delete(cid);
      }
    }
    notify("chat:spaces:"+JSON.stringify(visible));
  }
  function write(frame) {
    const bytes = encoder.encode(JSON.stringify(frame));
    return bytes.length <= ([4,14,16].includes(frame.t) ? 6144 : 4096) && !!send(peer, bytes);
  }
  const groupRefs=new Set();
  const refWhere=new Map();
  const requestedGroups=new Map();
  const pullScope=groupPullScope();
  const transfer=content(lines,history,write,append,show,notify,m=>!groupRefs.has(m.id),{
    allowed:cid=>refWhere.get(cid)?.has(requestedGroups.get(cid)) && pullScope.allowed(peer,cid,performance.now()),
    complete(m,bytes){
      pullScope.close(peer,m.id);
      requestedGroups.delete(m.id);
      notify({file:{name:m.name,bytes},target:peer});
    },
  });
  function pendingRequest(id) {
    return !accepted && !invitation && id==="request:"+pending && uuid.test(pending) &&
      uuid.test(requestFrame?.i) && Number.isSafeInteger(requestFrame.s);
  }
  function pendingText(id) {
    return accepted && uuid.test(id) && lines.find(l=>l.i===id && l.mine && !l.manifest &&
      !l.data && !l.expired && l.delivered===false);
  }
  function show(staged) {
    const progress=transfer.progress();
    notify("chat:lines:"+JSON.stringify(lines.map(l=>l.manifest ?
      {i:l.i,b:l.b,mine:l.mine,s:l.s,size:l.manifest.size,ownEmoji:l.ownEmoji,peerEmoji:l.peerEmoji,available:!!l.slot,delivered:l.delivered,
       percent:l.i===progress?.id ? progress.percent : undefined} :
      signer?.retrying && l.i!==staged && !signer.retrying(l.i) && pendingText(l.i)
        ? {...l,canRetry:true} : l)));
  }
  function append(item,display=true) {
    lines.push(item);
    if (lines.length > 100) transfer.clean(lines.shift());
    // Bound serialized text and manifests separately from inline attachments.
    // Leave room for 512 escaped message IDs and the envelope under 1 MiB.
    let metadata = 338000;
    for (let n=lines.length-1;n>=0;n--) {
      const size = encoder.encode(JSON.stringify({...lines[n],data:undefined})).length;
      if ((metadata -= size) < 0) {
        while (n-- >= 0) transfer.clean(lines.shift());
        break;
      }
    }
    let budget = historyBudget-occupied(roots)-occupied(documents);
    for (let n=lines.length-1;n>=0;n--) {
      const line = lines[n];
      if (line.data && (budget -= line.data.length) < 0) {
        delete line.data;
        line.expired = true;
      }
    }
    if(display) show(item.i);
  }
  return {
    ownsSpace:gid=>accepted && previews.has(gid),
    lastTextId:()=>lines.at(-1)?.i,
    lastRequestId:()=>"request:"+pending,
    pendingDelivery:id=>pendingRequest(id) || pendingText(id) ||
      (accepted && documents.some(d=>d.out===id && !d.pending && !d.revoked && !d.conflict)),
    async retryDocument(receipt) {
      const held=accepted && documents.find(d=>d.out===receipt);
      if (!held) return false;
      // Use the manual retry path: recheck rights and reconstruct the exact
      // stored ciphertext, including the delegation used on the first send.
      const deliveries=await notes.append(JSON.stringify({id:held.id,retry:true}));
      if (!deliveries || deliveries[0].receipt!==receipt) return false;
      return deliveries[0].packets;
    },
    retryDelivery(id) {
      if (!pendingRequest(id)) return this.retryText(id);
      const {i,s}=requestFrame;
      return write({t:0,b:"",cr:pending,i,s,fid:"request:"+i});
    },
    pendingText,
    refreshLines:show,
    retryText(id) {
      const line = this.pendingText(id);
      return !!line && write({t:2,b:line.b,i:id,s:line.s});
    },
    applyDelta,
    hasGrants:(gid,bundle)=>grantsMatch(bundle,roots.find(r=>r.m.gid===gid)),
    active:()=>transfer.active() || probes.active(),
    pump:async()=>probes.pump() || await transfer.pump(),
    catalog:()=>catalog(lines),
    async preview(id) {
      const line=lines.find(l=>(l.slot || l.data) && l.i===id);
      if(!line) return;
      if(line.slot) return this.save(id);
      return {name:line.b,bytes:Uint8Array.from(atob(line.data),c=>c.charCodeAt(0))};
    },
    async save(id) {
      const line=lines.find(l=>l.slot && l.i===id);
      if(!line) return;
      const bytes=await history.readFile(line.slot);
      if(bytes) return {name:line.b,bytes};
    },
    mirroredFile(source,cid) {
      return accepted && lines.find(l=>l.mine && l.delivered && !l.expired &&
        (l.data || l.slot) && l.mirrorSource===source && l.mirrorCid===cid);
    },
    pendingMirrors() {
      if (!accepted || !signer?.mirror) return [];
      return lines.filter(l=>l.pendingMirror && l.mine && l.delivered &&
        (!l.manifest || l.slot) && !l.expired && uuid.test(l.i));
    },
    snapshot() {
      return JSON.stringify({pending, requestFrame, invitation, accepted, lines, seen:[...seen], ...archive.snapshot(), ...(documents.length?{documents}:{}), ...(roots.length?{roots}:{})});
    },
    // Ask a holder for the bytes behind a reference attachment. The scope is opened by
    // requestGroupContent BEFORE the frame leaves, so the answer is admissible on
    // arrival; a refused send rolls the scope back. Nothing here claims to have fetched
    // bytes - it only asks, and the receive gate decides what may be appended.
    async fetchReference(cid,gid,channelId,epoch) {
      const scope=referenceScope(gid,channelId,epoch);
      if(!scope || transfer.progress() || !refWhere.get(cid)?.has(scope) || !accepted || !signer?.signRequest || !signer?.requestBytes || !signer?.pk) return false;
      const pk=signer.pk;
      if(!(pk instanceof Uint8Array) || pk.length!==32) return false;
      const requester=recipient;
      if(typeof requester!=="string" || !/^[0-9a-f]{64}$/.test(requester)) return false;
      // A fresh nonce per ask: the authorizer refuses a replayed one.
      const raw=new Uint8Array(12);
      crypto.getRandomValues(raw);
      const nonce=[...raw].map(b=>b.toString(16).padStart(2,"0")).join("");
      // ONE timestamp for the whole ask. Reading Date.now() separately for the signed
      // bytes and for the body would sign a different ts than the one sent, and the
      // holder verifies the signature over the body it receives.
      const ts=Date.now();
      const channelEpoch=epoch==null ? undefined : BigInt(epoch);
      let canonical;
      try {
        canonical=await signer.requestBytes(
          gid,cid,requester,nonce,BigInt(ts),
          channelId,channelEpoch,pk,
        );
      } catch { return false; }
      if(typeof canonical!=="string" || !accepted || !refWhere.get(cid)?.has(scope) || transfer.progress()) return false;
      if(pullScope.allowed(peer,cid,performance.now()) && requestedGroups.get(cid)!==scope) return false;
      requestedGroups.set(cid,scope);
      return requestGroupContent({
        gid,
        cid,
        requester,
        nonce,
        tsMs:BigInt(ts),
        channelId,channelEpoch,
        pubKey:pk,
        // Already produced by the wasm module above; pass it through unchanged rather
        // than assembling it a second time here.
        canonical:()=>canonical,
        sign:bytes=>signer.signRequest(new TextEncoder().encode(bytes)),
        holder:peer,
        scope:pullScope,
        write,
        now:performance.now(),
      });
    },
    async present() {
      if(accepted && !roots.length) for(const entry of saved.roots??[]){
        if(!await remember(entry,entry.own,true)) roots.push(entry);
      }
      notify("chat:"+(accepted ? "ready" : invitation ? "invite" : pending ? "waiting" : "available"));
      if (lines.length) show();
      if (accepted) await archive.present();
      if (accepted) showRoots();
      if(accepted) await notes.present();
    },
    get accepted(){return accepted;},
    appendNote(input){return accepted && notes.append(input);},
    communityRecipients(input,action){
      let request;
      try {request=JSON.parse(input);} catch {return;}
      const view=previews.get(request?.gid);
      const channel=action==="channel" ? request?.channel :
        action==="groupReaction" ? reactionChannel(view,request) : undefined;
      if (view?.audience && request?.audience===view.audience && canReach(view,channel))
        return audienceFor(view,channel);
    },
    async react(input){
      if(!accepted || !canWriteChannel) return false;
      let request;
      try {request=JSON.parse(input);} catch {return false;}
      const entry=roots.find(e=>e.m.gid===request?.gid);
      if(!entry?.ke || !previews.get(entry.m.gid)?.react) return false;
      const preview=previews.get(entry.m.gid);
      const channel=reactionChannel(preview,request);
      if(channel && !preview.restrictedTargets?.[channel]) return false;
      if(!canReach(preview,channel)) return false;
      const read=(r,draft,pr=entry.pr)=>readChannel({...entry,ke:entry.ke[0],r,pr},recipient,authorized,open,signer,draft);
      const {audience,kind,target,emoji,previous,publicReaction,previousPublic}=request;
      if(!validReaction(emoji)) return false;
      const signed=await read(entry.r,{reaction:true,audience,kind,target,emoji,previous,publicReaction,previousPublic});
      if(!signed?.reactionRow || !canReach(signed)) return false;
      if(channel && (signed.reactionRow.v!==7 || signed.reactionRow.cid!==channel ||
          JSON.stringify(signed.targets)!==JSON.stringify(preview.restrictedTargets[channel]) ||
          signed.publicReactionRow)) return false;
      if(!channel && signed.reactionRow.v!==4) return false;
      const rows=[...(entry.r??[]),signed.reactionRow];
      if((publicReaction===true)!==!!signed.publicReactionRow) return false;
      const pr=signed.publicReactionRow ? [...(entry.pr??[]),signed.publicReactionRow] : entry.pr;
      const view=await read(rows,undefined,pr);
      const r=retainedReactions(rows,view);
      if(!r || encoder.encode(JSON.stringify(roots.map(e=>e===entry?{...e,r,pr}:e))).length>spaceRoom()) return false;
      const doc=signer.document();
      if(!view || !doc?.length) return false;
      const docs={[recipient]:btoa(String.fromCharCode(...doc))};
      const bundle={m:entry.m,c:[],g:[],r:[signed.reactionRow],docs};
      if(signed.publicReactionRow){
        bundle.pr=pr.filter(row=>row.author===recipient && row.authorPublicKey===localKey && row.post===target);
        const seqs=new Set(bundle.pr.map(row=>row.seq));
        bundle.r=r.filter(row=>row.author===recipient && seqs.has(row.seq));
      }
      const deliveries=signed.targets.map(id=>({id,packets:groupFrames(bundle,id,false,true)
        .map(frame=>encoder.encode(JSON.stringify(frame)))}));
      entry.r=r;
      if(pr) entry.pr=pr;
      previews.set(entry.m.gid,view);
      showRoots();
      return deliveries;
    },
    async manageChannel(input){
      if(!accepted || !signer?.canWrite) return false;
      let request;
      try {request=JSON.parse(input);} catch {return false;}
      const entry=roots.find(e=>e.m.gid===request?.gid);
      if(!entry?.ke || !previews.get(entry.m.gid)?.manageChannels) return false;
      const {action,id,audience,name,description,category}=request;
      const read=(root,draft)=>readChannel({...root,ke:root.ke[0]},recipient,authorized,open,signer,draft);
      const signed=await read(entry,{manageChannel:true,action,id,audience,name,description,category});
      if(!signed?.channelControl || !canReach(signed)) return false;
      const candidate={...entry,c:[...entry.c,signed.channelControl]};
      if(encoder.encode(JSON.stringify(roots.map(r=>r===entry?candidate:r))).length>spaceRoom()) return false;
      const view=await read(candidate);
      const doc=signer.document();
      if(!view || !doc?.length || view.audience===audience) return false;
      const bundle={m:entry.m,c:[signed.channelControl],g:[],
        docs:{[recipient]:btoa(String.fromCharCode(...doc))}};
      const deliveries=signed.targets.map(id=>({id,packets:groupFrames(bundle,id,false,true)
        .map(frame=>encoder.encode(JSON.stringify(frame)))}));
      roots[roots.indexOf(entry)]=candidate;
      previews.set(entry.m.gid,view);
      showRoots();
      return deliveries;
    },
    async publish(input){
      if(!accepted || !canWriteChannel || !signer?.canWrite) return false;
      let request;
      try {request=JSON.parse(input);} catch {return false;}
      const entry=roots.find(e=>e.m.gid===request?.gid);
      const operation=request?.operation??"publish";
      const current=entry && previews.get(entry.m.gid);
      if(!["publish","edit","delete"].includes(operation) || !canReach(current) ||
          !(operation==="delete" ? current.removePost : current.publish)) return false;
      if(operation!=="publish" && (!Number.isSafeInteger(request.revision) ||
          !current.posts?.some(p=>p.id===request.target && p.author===recipient && p.revision===request.revision))) return false;
      if(!entry?.ke || typeof request.title!=="string" || typeof request.body!=="string") return false;
      const read=(root,draft)=>readChannel({...root,ke:root.ke[0]},recipient,authorized,open,signer,draft);
      const signed=await read(entry,{post:true,audience:request.audience,operation,target:request.target,revision:request.revision,title:request.title,body:request.body});
      if(!signed?.postRow || !signed.postControl || !canReach(signed)) return false;
      const candidate={...entry,c:[...entry.c,signed.postControl],p:[...(entry.p??[]),signed.postRow],
        received:[...(entry.received??[]),Date.now()]};
      if(encoder.encode(JSON.stringify(roots.map(r=>r===entry?candidate:r))).length>spaceRoom()) return false;
      const view=await read(candidate);
      const doc=signer.document();
      if(!view?.posts || !doc?.length) return false;
      const target=operation==="publish" ? recipient+":"+signed.postRow.seq : request.target;
      const visible=view.posts.find(p=>p.id===target);
      if(operation==="delete" ? !!visible : visible?.revision!==signed.postRow.seq) return false;
      const bundle={m:entry.m,c:[signed.postControl],g:[],p:[signed.postRow],
        docs:{[recipient]:btoa(String.fromCharCode(...doc))}};
      const deliveries=signed.targets.map(id=>({id,packets:groupFrames(bundle,id,false,true)
        .map(frame=>encoder.encode(JSON.stringify(frame)))}));
      roots[roots.indexOf(entry)]=candidate;
      previews.set(entry.m.gid,view);
      showRoots();
      return deliveries;
    },
    async reply(input){
      if(!accepted || !canWriteChannel) return false;
      let request;
      try {request=JSON.parse(input);} catch {return false;}
      const entry=roots.find(e=>e.m.gid===request?.gid);
      if(!entry?.ke || typeof request.body!=="string") return false;
      const preview=previews.get(entry.m.gid);
      if(request.comment!==undefined){
        if(request.channel!==undefined || request.image!==undefined || !preview?.comment ||
            !preview.posts?.some(p=>p.id===request.comment) || !canReach(preview)) return false;
      } else if(!preview?.write?.includes(request.channel) || !canReach(preview,request.channel)) return false;
      const read=(own,draft,pc=entry.pc)=>readChannel({...entry,ke:entry.ke[0],own,pc},recipient,authorized,open,signer,draft);
      const {channel,comment,operation,target,revision,body,image,publicComment}=request;
      const signed=await read(entry.own,{audience:request.audience,channel,comment,operation,target,revision,body,image,publicComment});
      if(!signed?.row || !canReach(signed)) return false;
      if((publicComment===true)!==!!signed.projection) return false;
      const pc=signed.projection ? [...(entry.pc??[]),signed.projection] : entry.pc;
      const own=[...entry.own,signed.row];
      if(encoder.encode(JSON.stringify(roots.map(r=>r===entry?{...r,own,pc}:r))).length>spaceRoom()) return false;
      const view=await read(own,undefined,pc);
      const doc=signer.document();
      if(!view || !doc?.length) return false;
      if(comment!==undefined){
        const thread=view.posts?.find(p=>p.id===comment)?.comments;
        if(!thread) return false;
        const id=operation==="edit" || operation==="delete" ? target : recipient+":"+signed.row.seq;
        const visible=thread.find(c=>c.id===id);
        if(operation==="delete" ? !!visible : visible?.revision!==signed.row.seq) return false;
      }
      const docs={[recipient]:btoa(String.fromCharCode(...doc))};
      // Only the owner distributes policy. Member replies are deltas against
      // the recipient's verified controls, including when both use browsers.
      // Never include restricted history in ordinary deliveries, or
      // replay an earlier grant to the recipients of a later epoch.
      const restricted=signed.row.v===3;
      const expected=preview.restrictedTargets?.[channel];
      if(restricted!==!!expected || (restricted &&
          (signed.row.channel!==channel || JSON.stringify(signed.targets)!==JSON.stringify(expected)))) return false;
      const rows=own.filter(row=>restricted
        ? row.v===3 && row.channel===channel && row.cepoch===signed.row.cepoch
        : row.v===2);
      const bundle={m:entry.m,c:[],g:rows,docs};
      const copies=pc?.filter(row=>row.author===recipient && row.authorPublicKey===localKey);
      if(!restricted && copies?.length) bundle.pc=copies;
      // Request one native receipt for the verified transfer. Per-slice
      // receipts would compete with messages on the same relay queue.
      const deliveries=signed.targets.map(id=>({id,packets:groupFrames(bundle,id,false,true)
        .map(frame=>encoder.encode(JSON.stringify(frame)))}));
      entry.own=own;
      if(pc) entry.pc=pc;
      previews.set(entry.m.gid,view);
      showRoots();
      return deliveries;
    },
    action(target, action, body) {
      if (target !== peer) return false;
      const i = crypto.randomUUID();
      const s = Date.now();
      if (action === "archive" && accepted) return archive.replace(body);
      if (action === "rtc") {
        return accepted && !!parseRtc(body) && write({t:rtcKind,v:2,b:body});
      }
      if (action === "request" && !accepted && !invitation) {
        const cr = pending ?? crypto.randomUUID();
        if (!write({t:0,b:"",cr,i,s,fid:"request:"+i})) return false;
        pending = cr;
        requestFrame = {i,s};
        notify("chat:waiting");
      } else if (action === "accept" && !accepted && invitation) {
        if (!write({t:1,b:"",cr:invitation,fid:"accept:"+peer+":"+i})) return false;
        accepted = true;
        notify("chat:ready");
      } else if (accepted && ["fetch","cancel","offer"].includes(action)) {
        return transfer.action(action,body,i,s);
      } else if (action === "react" && accepted) {
        let input;
        try { input = JSON.parse(body); } catch { return false; }
        const target = lines.find(line => line.i === input?.id);
        if (!target || !validReaction(input.emoji)) return false;
        const stamp = Math.max(s, (target.ownStamp ?? 0) + 1);
        if (!write({t:23,b:input.emoji,i:target.i,s:stamp,fid:"rx:"+target.i+":"+i})) return false;
        target.ownStamp = stamp;
        target.ownEmoji = input.emoji;
        show();
      } else if (action === "file" && accepted) {
        const file = outgoing(body,i,s,write);
        if (!file) return false;
        append(file);
        probes.track(file);
      } else if (action === "message" && accepted && typeof body === "string" &&
                 body.trim() && !body.trim().startsWith("xveil:space-recommendation:v1:")) {
        if (!write({t:2,b:body.trim(),i,s})) return false;
        notify("chat:sent:"+body.trim());
        append({i,s,b:body.trim(),mine:true,delivered:false});
      } else return false;
      return true;
    },
    receive(bytes) {
      let m, changed = false;
      try { m = JSON.parse(decoder.decode(bytes)); } catch { return; }
      if (typeof m?.b !== "string") return;
      if ((m.t===28 || m.t===29) && accepted) return notes.receive(m);
      if ((m.t===24 || m.t===25) && accepted) {
        const bundle=snapshot(m);
        if(!bundle) return false;
        // A first owner snapshot may contain only the default channel.
        // It creates the root even when this viewer has no epoch grant.
        const change=channelOnly(bundle) && (bundle.m?.owner!==peer || bundle.c[0].author!==peer ||
          roots.some(r=>r.m.gid===bundle.m?.gid && r.ke));
        if(change || (!bundle.c.length && (bundle.g.length || bundle.r?.length)) ||
            (bundle.p?.length && bundle.c.every(e=>e?.op==="checkpoint"))) return delta(bundle,m);
        return remember(bundle,[],false,m).then(changed=>{if(changed) showRoots();return changed;});
      }
      if (m.t === rtcKind && accepted) {
        const rtc = parseRtc(m.b);
        if (rtc) notify({rtc,peer});
        return false;
      }
      if (m.t === 1 && pending && pending === m.cr) {
        if (!accepted) {
          requestFrame = undefined;
          accepted = true;
          changed = true;
          notify("chat:ready");
        }
        if (typeof m.fid === "string" && /^accept:[0-9a-f]{64}:/.test(m.fid) &&
            uuid.test(m.fid.slice(72))) write({t:5,b:"",i:m.fid});
      } else if (m.t === 0 && !accepted && !invitation &&
                 typeof m.cr === "string" && uuid.test(m.cr)) {
        requestFrame = undefined;
        invitation = m.cr;
        changed = true;
        notify("chat:invite");
      } else if (m.t === 0 && accepted && invitation && m.cr === invitation) {
        write({t:1,b:"",cr:invitation,fid:"accept:"+peer+":"+crypto.randomUUID()});
      } else if (m.t === 2 && accepted && typeof m.i === "string" && m.i.length &&
                 encoder.encode(JSON.stringify(m.i)).length <= 200 && m.i.length <= 128 &&
                 !lines.some(l=>l.i===m.i && (l.mine || l.manifest)) && m.b.trim() && bytes.length <= 4096) {
        if (!seen.has(m.i)) {
          changed = true;
          seen.add(m.i);
          if (seen.size > 512) seen.delete(seen.values().next().value);
          append({i:m.i,s:Date.now(),b:m.b,mine:false});
        }
        write({t:5,b:"",i:m.i});
      } else if (accepted && [14,15,16,40].includes(m.t)) {
        return transfer.receive(m);
      } else if (accepted && m.t===11) {
        probes.nack(m.b);
        return false;
      } else if (accepted && (m.t === 3 || m.t === 4 || m.t === 10)) {
        const ack = i => { write({t:5,b:"",i}); };
        const file = receiveFile(m,seen,ack,write);
        if (!file || seen.has(file.i) || lines.some(l=>l.i===file.i)) return false;
        changed = true;
        seen.add(file.i);
        if (seen.size > 512) seen.delete(seen.values().next().value);
        append(file);
        ack(file.i);
      } else if (m.t === 23 && accepted && typeof m.i === "string" &&
                 m.i.length <= 128 && Number.isSafeInteger(m.s) && validReaction(m.b)) {
        const line = lines.find(l => l.i === m.i);
        // Match MessagingLocalChat's per-reactor ordering, including removals.
        if (line && (line.peerStamp == null || m.s > line.peerStamp ||
            (m.s === line.peerStamp && JSON.stringify({e:m.b}) > JSON.stringify({e:line.peerEmoji})))) {
          line.peerStamp = m.s;
          line.peerEmoji = m.b;
          changed = true;
          show();
        }
        const prefix = "rx:" + m.i + ":";
        if (typeof m.fid === "string" && m.fid.startsWith(prefix) &&
            uuid.test(m.fid.slice(prefix.length))) write({t:5,b:"",i:m.fid});
      } else if (m.t === 5 && accepted) {
        if(notes.confirm(m.i)) return false;
        const item = lines.find(line=>line.mine && line.i===m.i);
        if (item && !item.delivered) {
          item.delivered = true;
          if (signer?.mirror && !item.expired && uuid.test(item.i)) {
            item.pendingMirror = true;
            signer.mirror();
          }
          show();
        }
      }
      if (m.t === 0 && invitation && invitation === m.cr &&
          typeof m.i === "string" && uuid.test(m.i) && m.fid === "request:"+m.i)
        write({t:5,b:"",i:m.fid});
      return changed;
    },
  };
}
