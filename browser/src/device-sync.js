import { bytesToHex, hexToBytes } from "@noble/hashes/utils.js";
import { manifest, validate } from "./content.js";
import { sha256 } from "@noble/hashes/sha2.js";
import { groupFrames, snapshots } from "./spaces.js";

const encode = new TextEncoder();
const decode = new TextDecoder("utf-8",{fatal:true});

// No direct chat frames here. The remote device is authenticated by the
// transport, the roster by its own sovereign key, and each event by its writer.
export function deviceHistory(pin, local, identity, active, saved = {}) {
  const device = hexToBytes(local);
  const gid = bytesToHex(pin.subarray(0,32));
  const sources = new Map();
  let current = saved;
  let chats = {};
  function verify(bundle) {
    const data = JSON.stringify(bundle);
    if (encode.encode(data).length > 1048576) return;
    const result = globalThis.xveilDeviceHistory(data,pin,device,identity,active);
    if (!result) return;
    return JSON.parse(result);
  }
  // The outbox is local state. Never merge it from a peer's snapshot.
  const roster = {...saved};
  delete roster.outbox;
  let policy = saved.m && verify(roster);
  if (policy) chats = policy.chats;
  const source = pin.slice(64,96);
  const destination = bytesToHex(source);
  const retryAt = new Map();
  function authorized() {
    return policy?.members?.includes(identity) && source.some(Boolean) && destination!==local;
  }
  function transfer(row) {
    const delta = {mid:gid,mh:bytesToHex(pin.slice(32,48)),c:[],g:[row]};
    const frames = groupFrames(delta,destination,false,true);
    const id = frames.length===1 ? frames[0].fid : "grpa:"+JSON.parse(frames[0].b).tid;
    return {id, source, packets:frames.map(f=>encode.encode(JSON.stringify(f)))};
  }
  function defer(id,now) {
    const delay=Math.min(120000,(retryAt.get(id)?.delay ?? 7500)*2);
    retryAt.set(id,{delay,until:now+delay});
  }
  const base64 = bytes => btoa(String.fromCharCode(...bytes));
  function enqueue(row,pk,sign,file,cloud=false) {
    const sig = sign(encode.encode(JSON.stringify(row)));
    if (!sig) return;
    const signed = {...row,sig:base64(sig),apk:base64(pk)};
    const copy=transfer(signed);
    const queue={...current.outbox,[copy.id]:signed};
    const updated = {...current,next:row.seq+1,outbox:queue};
    let checked;
    if (cloud) {
      updated.g=[...current.g,signed];
      checked=verify(updated);
      if (!checked?.cloud || checked.deferredCloud) return;
      if (cloud.trash) {
        const {id,deletedAt,revision,cid}=cloud.trash;
        if (checked.cloud.some(r=>r.id===id && r.type!=="folder") ||
            !checked.deletions.some(d=>d.id===id && d.revision===revision+1 && d.modified===deletedAt)) return;
        updated.trash=[cloud.trash,...(current.trash??[])];
        updated.slots={...current.slots,[cid]:current.slots?.[cid]??crypto.randomUUID()};
      } else if (cloud.restore) {
        const {id,cid,manifestName,ps,revision}=cloud.restore;
        if (!checked.cloud.some(r=>r.type==="file" && r.id===id && r.source===local &&
            r.cid===cid && r.revision===revision+2)) return;
        updated.trash=current.trash.filter(r=>r.id!==id);
        updated.layouts={...current.layouts,[cid]:{manifestName,ps}};
      } else if (cloud.metadata) {
        const updated=checked.cloud.find(r=>r.type==="file" && r.id===cloud.id);
        if (!updated || updated.modified!==row.ts || updated.name!==cloud.name ||
            updated.parent!==cloud.parent || updated.source!==cloud.source ||
            updated.cid!==cloud.cid || updated.revision!==cloud.revision) return;
      } else if (cloud.note) {
        const heads=checked.cloud.filter(r=>r.id===cloud.id && r.type==="note");
        if (heads.length!==1 || heads[0].cid!==file.id || heads[0].revision!==cloud.rev ||
            heads[0].source!==local) return;
      } else if (file) {
        if (!checked.cloud.some(r=>r.id===cloud.id && r.cid===file.id && r.source===local)) return;
      } else {
        const folder=checked.cloud.find(r=>r.id===cloud.id && r.type==="folder");
        if (cloud.deleted ? folder : (!folder || folder.revision!==cloud.rev ||
            folder.name!==cloud.name || folder.parent!==cloud.parent)) return;
      }
      if (file) updated.slots={...current.slots,[file.id]:current.slots?.[file.id] ?? crypto.randomUUID()};
    }
    if (encode.encode(JSON.stringify(queue)).length > 131072 ||
        encode.encode(JSON.stringify(updated)).length > 1048576) return;
    current = updated;
    if (checked) policy=checked;
    defer(copy.id,performance.now());
    return {...copy,cid:file?.id,trashSlot:cloud.trash && updated.slots[cloud.trash.cid]};
  }
  function localFile(cid) {
    if (!authorized() || !current.slots?.[cid]) return;
    const item=policy.cloud.find(r=>r.cid===cid && r.source===local);
    if (item) return {...item,...current.layouts?.[cid],slot:current.slots[cid]};
  }
  function fits(item) {
    const sizes=new Map(policy.cloud.filter(r=>r.source===local).map(r=>[r.cid,r.size]));
    for (const r of current.trash??[]) sizes.set(r.cid,r.size);
    sizes.set(item.cid,item.size);
    return [...sizes.values()].reduce((a,b)=>a+b,0)<=64*1024*1024;
  }
  function noteHeads(id) {
    if (!authorized() || policy.deferredCloud) return [];
    return policy.cloud.filter(r=>r.type==="note" && r.id===id);
  }
  function noteVersions(heads) {
    return JSON.stringify(heads.map(r=>[r.cid,r.revision,r.modified,r.name,r.parent,r.source]));
  }
  function trashed(replace) {
    if (!authorized()) return;
    return current.trash?.find(r=>r.id===replace?.id && r.cid===replace.cid && r.deletedAt===replace.deletedAt);
  }
  function canRestore(item) {
    return !policy.deferredCloud && !policy.cloud.some(r=>r.type!=="folder" && r.id===item.id) &&
      policy.deletions.some(d=>d.id===item.id && d.revision===item.revision+1 && d.modified===item.deletedAt);
  }
  function trashFile(replace) {
    const item=trashed(replace);
    if(item && current.slots?.[item.cid]) return {...item,slot:current.slots[item.cid]};
  }
  return {
    snapshot: () => JSON.stringify(current),
    pending: () => Object.keys(current.outbox ?? {}).length,
    peers: () => Object.keys(chats),
    writable: authorized,
    // A linked sender may be ahead of this browser. Reapply the same signed
    // history when due, even if the sender never sends another snapshot.
    refreshCloud() {
      if (!authorized() || !policy.deferredCloud || Date.now()<policy.nextCloudCheck) return false;
      const {outbox,...saved}=current;
      const checked=verify(saved);
      if (!checked || checked.removed) return false;
      policy=checked;
      chats=checked.chats;
      return true;
    },
    cloud: () => policy?.cloud ?? [],
    localFile,
    trashFile,
    note(id) {
      const heads=noteHeads(id);
      if (!heads.length || heads.length>32 || heads.some(r=>!r.source || r.size<1 || r.size>1048576) ||
          heads.reduce((sum,r)=>sum+r.size,0)>2097152) return;
      return {heads,version:noteVersions(heads)};
    },
    trash:()=>authorized() ? (current.trash??[]).map(r=>({...r,type:"trash",restorable:canRestore(r),deferred:policy.deferredCloud})) : [],
    purge(replace) {
      const item=trashed(replace);
      if (!item) return false;
      current.trash=current.trash.filter(r=>r!==item);
      return true;
    },
    recycle({operation,replace},bytes,layout,pk,sign) {
      if (!authorized() || policy.deferredCloud || Object.keys(current.outbox??{}).length>=64) return;
      const seq=current.next??0;
      if (!Number.isSafeInteger(seq) || seq<0 || seq>=2147483647) return;
      const ts=Date.now();
      const restoring=operation==="restore";
      if (!restoring && operation!=="trash") return;
      const item=restoring ? trashed(replace) : policy.cloud.find(r=>r.type==="file" && r.id===replace?.id);
      if (!item || !(bytes instanceof Uint8Array) || item.size!==bytes.length ||
          !Number.isSafeInteger(item.revision+2) || !fits(item)) return;
      if (restoring) {
        if (!canRestore(item) || item.deletedAt>=ts) return;
        layout=item;
      } else if (!layout || !item.source || item.modified>=ts || (current.trash?.length??0)>=256 ||
          current.trash?.some(r=>r.id===item.id) ||
          ["name","cid","revision","modified","parent","source"].some(k=>item[k]!==replace[k])) return;
      const {id,cid,name,size,created,mime,thumb,parent}=item;
      const {manifestName,ps}=layout;
      const m=manifest(manifestName,bytes,id,ts,ps);
      if (!validate(m) || m.id!==cid) return;
      const p=restoring ? {type:"file",name,cid,size,created,rev:item.revision+2,mime,
        ...(parent && policy.cloud.some(r=>r.type==="folder" && r.id===parent)?{folder:parent}:{}),thumb}
        : {del:true,rev:item.revision+1};
      const body=JSON.stringify({v:1,k:"cloudEntry",id,ts,p});
      const row={gid,author:identity,seq,prev:"",body,pv:policy.pv,ts};
      if (restoring) row.att={k:"cloud",d:"AA==",w:1,h:1,cid};
      return enqueue(row,pk,sign,null,restoring ? {restore:item} :
        {trash:{...item,manifestName,ps:m.ps,deletedAt:ts}});
    },
    pruneFiles(remove) {
      // A stale device document or clock can temporarily hide otherwise live
      // rows. Never interpret a failed verification as a signed withdrawal.
      if (!policy?.removed && (!authorized() || policy.deferredCloud)) return;
      for (const [cid,slot] of Object.entries(current.slots ?? {})) {
        if (localFile(cid) || (!policy.removed && current.trash?.some(r=>r.cid===cid))) continue;
        if (current.layouts) delete current.layouts[cid];
        remove(slot);
        delete current.slots[cid];
      }
    },
    publish({parent=null,name,bytes,replace,operation,version},pk,sign) {
      if (!authorized() || Object.keys(current.outbox ?? {}).length>=64 ||
          typeof name!=="string" || !name.trim() || name.length>180 ||
          (parent!=null && !policy.cloud.some(r=>r.type==="folder" && r.id===parent))) return;
      const seq = current.next ?? 0;
      if (!Number.isSafeInteger(seq) || seq<0 || seq>=2147483647) return;
      const ts=Date.now();
      if (operation==="note") {
        if (!bytes?.length || bytes.length>1048576 || policy.deferredCloud) return;
        const heads=replace ? noteHeads(replace.id) : [];
        const old=heads[0];
        if (replace!=null && (!old || noteVersions(heads)!==version || heads.length>32 ||
            heads.some(r=>r.modified>=ts) || old.parent!==parent)) return;
        const id=old?.id ?? crypto.randomUUID();
        const file=manifest(name,bytes,id,ts);
        if (!validate(file) || !fits({cid:file.id,size:bytes.length}) ||
            (heads.length===1 && file.id===old.cid)) return;
        const rev=(old?.revision??0)+1;
        const parents=heads.map(r=>r.cid).filter(cid=>cid!==file.id).sort();
        const p={type:"note",name,cid:file.id,size:file.size,created:old?.created??ts,
          rev,mime:"text/plain; charset=utf-8",...(parent?{folder:parent}:{}),
          ...(parents.length?{parents}:{})};
        const body=JSON.stringify({v:1,k:"cloudEntry",id,ts,p});
        const row={gid,author:identity,seq,prev:"",body,pv:policy.pv,ts,
          att:{k:"cloud",d:"AA==",w:1,h:1,cid:file.id}};
        return enqueue(row,pk,sign,file,{id,note:true,rev});
      }
      if (!bytes && replace?.type==="file") {
        const old=policy.cloud.find(r=>r.type==="file" && r.id===replace.id);
        if (!old || old.modified>=ts || !["rename","move"].includes(operation) ||
            ["revision","modified","created","name","cid","parent"].some(k=>old[k]!==replace[k])) return;
        if (operation==="move" ? (name!==old.name || parent===old.parent)
                               : (name===old.name || parent!==old.parent)) return;
        // A metadata-only event never advertises this device as a holder.
        const p={type:"file",name,cid:old.cid,size:old.size,created:old.created,rev:old.revision,
          mime:old.mime,...(parent?{folder:parent}:{}),thumb:old.thumb};
        const body=JSON.stringify({v:1,k:"cloudEntry",id:old.id,ts,p});
        return enqueue({gid,author:identity,seq,prev:"",body,pv:policy.pv,ts},pk,sign,
          null,{...old,name,parent,metadata:true});
      }
      if (!bytes) {
        const folders=new Map(policy.cloud.filter(r=>r.type==="folder").map(r=>[r.id,r]));
        const previous=folders.get(replace?.id);
        const deleted=operation==="delete";
        if (operation!==undefined) {
          if (!previous || !["rename","move","delete"].includes(operation) ||
              ["revision","created","modified","parent","name"].some(k=>previous[k]!==replace[k]) ||
              previous.modified>=ts || !Number.isSafeInteger(previous.revision+1)) return;
          if (operation==="move") {
            if (previous.name!==name || previous.parent===parent) return;
            const visited=new Set([previous.id]);
            for (let id=parent;id!=null;id=folders.get(id)?.parent) {
              if (visited.has(id) || !folders.has(id)) return;
              visited.add(id);
            }
          } else {
            if (parent!==previous.parent) return;
            if (deleted ? name!==previous.name : name===previous.name) return;
          }
        } else if (replace!=null) return;
        const id=previous?.id ?? crypto.randomUUID();
        const rev=(previous?.revision ?? 0)+1;
        const p=deleted ? {del:true,rev} : {name,created:previous?.created??ts,rev};
        if (parent) p.parent=parent;
        const body=JSON.stringify({v:1,k:"cloudFolder",id,ts,p});
        return enqueue({gid,author:identity,seq,prev:"",body,pv:policy.pv,ts},pk,sign,
          null,{id,rev,deleted,name,parent});
      }
      if (operation!==undefined) return;
      const old=replace && policy.cloud.find(r=>r.type==="file" && r.id===replace.id &&
        r.cid===replace.cid && r.parent===parent && r.revision===replace.revision &&
        r.modified===replace.modified && r.name===name);
      if (replace!=null && !old) return;
      const id=old?.id ?? crypto.randomUUID();
      if (old && old.modified>=ts) return;
      const file=manifest(name,bytes,id,ts);
      if (!validate(file) || old?.cid===file.id) return;
      const sizes=new Map(policy.cloud.filter(r=>r!==old && r.source===local).map(r=>[r.cid,r.size]));
      for (const r of current.trash??[]) sizes.set(r.cid,r.size);
      sizes.set(file.id,file.size);
      if ([...sizes.values()].reduce((a,b)=>a+b,0)>64*1024*1024) return;
      const p={type:"file",name,cid:file.id,size:file.size,created:old?.created??ts,
          rev:(old?.revision??0)+1,...(parent?{folder:parent}:{})};
      const body=JSON.stringify({v:1,k:"cloudEntry",id,ts,p});
      const row={gid,author:identity,seq,prev:"",body,pv:policy.pv,ts};
      row.att={k:"cloud",d:"AA==",w:1,h:1,cid:file.id};
      return enqueue(row,pk,sign,file,{id});
    },
    messages: peer => typeof peer==="string" && peer.startsWith("cloud:")
      ? (policy?.cloud ?? []).filter(r=>r.id===peer.slice(6) && r.source && r.cid)
      : Object.hasOwn(chats,peer) ? chats[peer] : [],
    canServe: sender => authorized() && sender===destination,
    // Retry the same signed row in fresh transport ciphertext. The digest,
    // sequence number and message id must survive a lost receipt or reload.
    retries(now=performance.now()) {
      if (!authorized()) return [];
      const due=[];
      for (const [id,row] of Object.entries(current.outbox ?? {})) {
        if (now<(retryAt.get(id)?.until ?? 0)) continue;
        const copy=transfer(row);
        if (copy.id!==id) continue;
        defer(id,now);
        due.push(copy);
        if (due.length===4) break;
      }
      return due;
    },
    // Send only completed sends to the source named in the grant.
    // Never let the native client enqueue the user's message for a second send.
    mirror(peer, line, pk, sign) {
      if (!authorized() || Object.keys(current.outbox ?? {}).length>=64 ||
          !line.mine || !line.delivered ||
          line.expired || !line.b ||
          !/^[a-f0-9]{64}$/.test(peer)) return;
      const file = line.data ? manifest(line.b, Uint8Array.from(atob(line.data),
        c=>c.charCodeAt(0)),line.i,line.s) : line.manifest;
      if ((line.data || line.manifest) && (!validate(file) || file.name!==line.b ||
          file.mid!==line.i || (line.manifest && !line.slot))) return;
      const seq = current.next ?? 0;
      if (!Number.isSafeInteger(seq) || seq<0 || seq>=2147483647) return;
      const body = JSON.stringify({v:1,k:"msgMirror",id:line.i,ts:line.s,
        p:{peer,dir:"outgoing",body:line.b,st:"delivered",
          ...(file ? {cid:file.id,fname:file.name,fsize:file.size} : {})}});
      const row = {gid,author:identity,seq,prev:"",body,pv:policy.pv,ts:line.s};
      if (file) row.att={k:"file",d:"AA==",w:1,h:1,cid:file.id};
      return enqueue(row,pk,sign,file);
    },
    receive(packet,stageReceipt) {
      if (packet.length <= 32 || packet.length > 6176) return false;
      const sender = bytesToHex(packet.subarray(0,32));
      if (sender === local) return false;
      let frame;
      try { frame = JSON.parse(decode.decode(packet.subarray(32))); }
      catch { return false; }
      if (frame?.t===5 && sender===destination && typeof frame.i==="string" &&
          Object.hasOwn(current.outbox ?? {},frame.i)) {
        delete current.outbox[frame.i];
        retryAt.delete(frame.i);
        if (!Object.keys(current.outbox).length) delete current.outbox;
        return true;
      }
      if (!frame || ![24,25].includes(frame.t)) return false;
      if (!sources.has(sender)) {
        if (sources.size >= 8) return false;
        sources.set(sender,[snapshots(local),snapshots(identity)]);
      }
      const [byDevice,byIdentity] = sources.get(sender);
      const bundle = byDevice(frame) ?? byIdentity(frame);
      if (!bundle) return false;
      if (!bundle.m) {
        if (bundle.mid !== gid || !current.m ||
            bundle.mh !== bytesToHex(sha256(encode.encode(JSON.stringify(current.m)))).slice(0,32)) return false;
        bundle.m = current.m;
        bundle.c = current.c;
      }
      if (bundle.m.gid !== gid || current.c?.some((e,i)=>e.sig!==bundle.c[i]?.sig)) return false;
      const known = new Set((current.g??[]).map(row=>row.sig));
      const next = {m:bundle.m,c:bundle.c,next:current.next,g:[...(current.g??[]),
        ...bundle.g.filter(row=>!known.has(row?.sig))]};
      let checked = verify(next);
      if (!checked) {
        // The signed control prefix can outgrow a full message journal.
        // Only a verified removal of THIS device can discard its history.
        if (next.c.length <= (current.c?.length ?? 0)) return false;
        checked = verify({...next,g:[]});
        if (!checked?.removed) return false;
      }
      const updated = {m:next.m,c:next.c,g:checked.rows,next:current.next};
      if (current.slots) updated.slots=current.slots;
      if (!checked.removed && current.trash) updated.trash=current.trash;
      if (!checked.removed && current.layouts) updated.layouts=current.layouts;
      if (current.outbox && !checked.removed) updated.outbox=current.outbox;
      if (encode.encode(JSON.stringify(updated)).length>1048576) return false;
      policy = checked;
      current = updated;
      chats = checked.chats;
      // A receipt covers the entire native transfer. A partially supported
      // snapshot (e.g. preferences or keys) must remain retryable. Compare
      // duplicates to the committed row, not just its untrusted signature.
      if (stageReceipt && authorized() && sender===destination &&
          Object.keys(bundle).every(k=>["mid","mh","m","c","g","docs","r","ov","rcpt","tx"].includes(k)) &&
          (bundle.r===undefined || (Array.isArray(bundle.r) && !bundle.r.length))) {
        const accepted=new Map(checked.rows.map(row=>[row.sig,JSON.stringify(row)]));
        if (bundle.g.every(row=>accepted.get(row.sig)===JSON.stringify(row))) {
          if (frame.t===24) stageReceipt(source,{t:5,b:"",i:frame.fid});
          else {
            const part=JSON.parse(frame.b);
            if (part.a===1) stageReceipt(source,{t:5,b:"",i:"grpa:"+part.tid});
          }
        }
      }
      return true;
    },
  };
}
