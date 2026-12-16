import { readNote, extendChannel, groupFrames, snapshots, spaceRoot, readChannel, signedChannels } from "./spaces.js";
import { catalog } from "./media.js";
import { parseRtc, rtcKind } from "./rtc-wire.js";
import { content } from "./content.js";
import { outgoing, receiver } from "./files.js";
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
  let pending = request, invitation = offer, accepted = saved.accepted === true;
  const seen = new Set(ids);
  const receiveFile = receiver();
  const snapshot=snapshots(recipient);
  const cloud=snapshots(recipient,{cloud:true});
  // Persist only authenticated, encrypted native snapshots. Rebuild the
  // clear view on every lookup, with the current device authorizations.
  const documents=saved.documents??[];
  const notes=new Map();
  const read=frame=>readNote(frame,peer,recipient,authorized,signer?.openCloud);
  function showNotes(){
    notify("chat:documents:"+JSON.stringify([...notes.values()].filter(n=>n.text)
      .map(({id,text})=>({id,text}))));
  }
  async function receiveNote(frame){
    if(!frame || !["invite","snapshot","delta"].includes(frame.kind)) return false;
    const note=await read(frame);
    if(!note) return false;
    const index=documents.findIndex(d=>d.id===note.id);
    const old=notes.get(note.id);
    if(index<0){
      if(frame.kind!=="invite" || note.revoked || documents.length>=8) return false;
    }else if(documents[index].revoked){
      // A fresh grant must extend the chain that withdrew access. The
      // fence is local journal state, never parsed from the sender's JSON.
      const fence=documents[index];
      if(frame.kind!=="invite" || note.revoked || note.root!==fence.root ||
         note.log.length<=fence.count || note.log[fence.count-1]!==fence.last) return false;
    }else{
      if(!old || old.root!==note.root || old.log.some((v,i)=>note.log[i]!==v) ||
         (!note.revoked && old.ops.some(v=>!note.ops.includes(v))) ||
         (old.log.length===note.log.length && old.ops.length===note.ops.length)) return false;
    }
    const next=documents.slice();
    // A revocation always frees space, even with a full cache.
    next[index<0?next.length:index]=note.revoked ?
      {id:note.id,revoked:true,root:note.root,count:note.log.length,last:note.log.at(-1)} :
      {id:note.id,frame};
    if(encoder.encode(JSON.stringify(next)).length>48000) return false;
    documents.splice(0,documents.length,...next);
    if(note.revoked) notes.delete(note.id);
    else notes.set(note.id,note);
    showNotes();
    return true;
  }
  const roots=[];
  const previews=new Map();
  async function remember({m,c,g,ke,docs},local=[],restoring=false){
    const root=spaceRoot(m,peer,authorized);
    if(!root) return false;
    const existing=roots.find(entry=>entry.m.gid===root.gid);
    if(existing && (existing.m.msig!==root.msig || !Array.isArray(c) ||
       c.length<existing.c.length || existing.c.some((row,i)=>row.sig!==c[i]?.sig))) return false;
    if(!existing && roots.length>=16) return false;
    const candidate={m:root,c:[],own:existing?.own??local};
    const fits=()=>encoder.encode(JSON.stringify([...roots.filter(r=>r!==existing),candidate])).length<=48000;
    if(Array.isArray(c) && c.length<=64){
      candidate.c=c;
      if(!fits() || !signedChannels(root,c,authorized)) candidate.c=[];
    }
    if(!fits() || (existing && !candidate.c.length)) return false;
    // A native follow-up may omit a key already delivered. The signed
    // policy must match exactly. readChannel rechecks the inclusion proof.
    if(ke===undefined && existing && candidate.c.length===existing.c.length) ke=existing.ke;
    let messages;
    if(candidate.c.length && Array.isArray(g) && g.length<=32 && Array.isArray(ke) && ke.length===1){
      // An owner can echo our rows. Keep only the locally committed copy,
      // never import a new chain for this author from a remote snapshot.
      if(g.some(row=>row?.author===recipient && (!Number.isSafeInteger(row.seq) ||
          !row.sig || candidate.own[row.seq]?.sig!==row.sig))) return false;
      g=g.filter(row=>row?.author!==recipient);
      const members={};
      for(const row of g){
        const id=row?.author;
        if(!/^[a-f0-9]{64}$/.test(id)) return false;
        if(id===peer) continue;
        const proof=existing?.docs?.[id]??docs?.[id];
        if(typeof proof==="string") members[id]=proof;
      }
      if(Object.keys(members).length) candidate.docs=members;
      candidate.g=g;
      candidate.ke=ke;
      if(fits()) messages=await readChannel({...candidate,ke:ke[0]},recipient,authorized,open,signer);
      if(!messages){delete candidate.g;delete candidate.ke;delete candidate.docs;}
    }
    if(candidate.own.length && !messages){
      if(!existing || c.length===existing.c.length) return false;
      // A newer signed policy supersedes prior write access even if the
      // new epoch cannot be opened. Preserve our chain but hide the preview.
      delete candidate.g;
      delete candidate.ke;
    }
    if(existing && existing.c.length===c.length &&
       (!messages || g.length<=(existing.g?.length??-1) ||
        existing.g?.some(row=>!g.some(r=>r.author===row.author && r.seq===row.seq && r.sig===row.sig)))) return false;
    if(restoring && (candidate.c.length!==c.length || (g?.length && !messages))) return false;
    if(existing) roots[roots.indexOf(existing)]=candidate;
    else roots.push(candidate);
    previews.set(root.gid,messages??[]);
    return true;
  }
  async function applyDelta(bundle){
    const gid=bundle.mid??bundle.m.gid;
    const held=roots.find(r=>r.m.gid===gid);
    const candidate=extendChannel(held,bundle);
    if(!candidate || bundle.g.some(r=>r.author===recipient) || !previews.has(gid)) return;
    const changed=candidate.g.length>held.g.length;
    if(changed){
      if(!await remember(candidate)) return;
      showRoots();
    } else if(!previews.get(gid)?.messages ||
        !spaceRoot(held.m,peer,authorized) ||
        !await readChannel({...held,ke:held.ke[0]},recipient,authorized,open,signer)) return;
    return changed;
  }
  async function delta(bundle,frame){
    const gid=bundle.mid??bundle.m.gid;
    const local=roots.some(r=>r.m.gid===gid);
    if(!local && !bundle.g.every(row=>row?.author===peer)) return false;
    const changed=local ? await applyDelta(bundle) : await signer?.route?.(peer,gid,bundle);
    if(changed===undefined) return false;
    // A receipt applies to the whole transfer, including any non-message
    // records. Only acknowledge the supported, fully committed subset.
    if(Object.keys(bundle).every(k=>["m","mid","mh","c","g","docs","ov","rcpt","r"].includes(k)) &&
        (bundle.r===undefined || (Array.isArray(bundle.r) && !bundle.r.length))){
      if(frame.t===24) write({t:5,b:"",i:frame.fid});
      else {
        const part=JSON.parse(frame.b);
        if(part.a===1) write({t:5,b:"",i:"grpa:"+part.tid});
      }
    }
    return local && changed;
  }
  function canReach(view){
    return signer?.canWrite && view?.targets?.includes(peer) &&
      view.targets.every(id=>id===peer || signer.available(id));
  }
  function showRoots(){
    if(!roots.length) return;
    const visible=roots.filter(e=>previews.has(e.m.gid)).map(({m,c})=>{
      const view=previews.get(m.gid);
      return {
        gid:m.gid,name:m.name,desc:m.desc,
        channels:signedChannels(m,c,authorized)??[],messages:view?.messages??[],
        write:canReach(view) ? view.write : undefined,
        missing:signer?.canWrite ? view?.targets?.filter(id=>id!==peer && !signer.available(id)) : undefined,
      };
    });
    notify("chat:spaces:"+JSON.stringify(visible));
  }
  function write(frame) {
    const bytes = encoder.encode(JSON.stringify(frame));
    return bytes.length <= ([4,14,16].includes(frame.t) ? 6144 : 4096) && !!send(peer, bytes);
  }
  const transfer=content(lines,history,write,append,show,notify);
  function show() {
    const progress=transfer.progress();
    notify("chat:lines:"+JSON.stringify(lines.map(l=>l.manifest ?
      {i:l.i,b:l.b,mine:l.mine,s:l.s,size:l.manifest.size,ownEmoji:l.ownEmoji,peerEmoji:l.peerEmoji,available:!!l.slot,delivered:l.delivered,
       percent:l.i===progress?.id ? progress.percent : undefined} : l)));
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
    let budget = 480000;
    for (let n=lines.length-1;n>=0;n--) {
      const line = lines[n];
      if (line.data && (budget -= line.data.length) < 0) {
        delete line.data;
        line.expired = true;
      }
    }
    if(display) show();
  }
  return {
    ownsSpace:gid=>accepted && previews.has(gid),
    applyDelta,
    active:transfer.active,
    pump:transfer.pump,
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
    snapshot() {
      return JSON.stringify({pending, invitation, accepted, lines, seen:[...seen], ...(documents.length?{documents}:{}), ...(roots.length?{roots}:{})});
    },
    async present() {
      if(accepted && !roots.length) for(const entry of saved.roots??[]){
        if(!await remember(entry,entry.own,true)) roots.push(entry);
      }
      notify("chat:"+(accepted ? "ready" : invitation ? "invite" : pending ? "waiting" : "available"));
      if (lines.length) show();
      if (accepted) showRoots();
      if(accepted && documents.length){
        notes.clear();
        for(const {frame,revoked} of documents){
          if(revoked) continue;
          const note=await read(frame);
          if(note) notes.set(note.id,note);
        }
        showNotes();
      }
    },
    get accepted(){return accepted;},
    async reply(input){
      if(!accepted || !signer?.canWrite) return false;
      let request;
      try {request=JSON.parse(input);} catch {return false;}
      const entry=roots.find(e=>e.m.gid===request?.gid);
      if(!entry?.ke || !previews.get(entry.m.gid)?.write?.includes(request.channel) || typeof request.body!=="string") return false;
      const read=(own,draft)=>readChannel({...entry,ke:entry.ke[0],own},recipient,authorized,open,signer,draft);
      const signed=await read(entry.own,{channel:request.channel,body:request.body});
      if(!signed?.row || !canReach(signed)) return false;
      const own=[...entry.own,signed.row];
      if(encoder.encode(JSON.stringify(roots.map(r=>r===entry?{...r,own}:r))).length>48000) return false;
      const view=await read(own);
      const doc=signer.document();
      if(!view || !doc?.length) return false;
      const docs={[recipient]:btoa(String.fromCharCode(...doc))};
      const bundle={m:entry.m,c:entry.c,g:own,docs};
      const deliveries=signed.targets.map(id=>({id,packets:groupFrames(bundle,id)
        .map(frame=>encoder.encode(JSON.stringify(frame)))}));
      entry.own=own;
      previews.set(entry.m.gid,view);
      showRoots();
      return deliveries;
    },
    action(target, action, body) {
      if (target !== peer) return false;
      const i = crypto.randomUUID();
      const s = Date.now();
      if (action === "rtc") {
        return accepted && !!parseRtc(body) && write({t:rtcKind,b:body});
      }
      if (action === "request" && !accepted && !invitation) {
        const cr = pending ?? crypto.randomUUID();
        if (!write({t:0,b:"",cr,i,s,fid:"request:"+i})) return false;
        pending = cr;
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
      if ((m.t===28 || m.t===29) && accepted) return receiveNote(cloud(m));
      if ((m.t===24 || m.t===25) && accepted) {
        const bundle=snapshot(m);
        if(!bundle) return false;
        if(!bundle.c.length && bundle.g.length) return delta(bundle,m);
        return remember(bundle).then(changed=>{if(changed) showRoots();return changed;});
      }
      if (m.t === rtcKind && accepted) {
        const rtc = parseRtc(m.b);
        if (rtc) notify({rtc,peer});
        return false;
      }
      if (m.t === 1 && pending && pending === m.cr) {
        if (!accepted) {
          accepted = true;
          changed = true;
          notify("chat:ready");
        }
        if (typeof m.fid === "string" && /^accept:[0-9a-f]{64}:/.test(m.fid) &&
            uuid.test(m.fid.slice(72))) write({t:5,b:"",i:m.fid});
      } else if (m.t === 0 && !accepted && !invitation &&
                 typeof m.cr === "string" && uuid.test(m.cr)) {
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
      } else if (accepted && [14,15,16].includes(m.t)) {
        return transfer.receive(m);
      } else if (accepted && (m.t === 3 || m.t === 4)) {
        const ack = i => { write({t:5,b:"",i}); };
        const file = receiveFile(m,seen,ack);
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
        const item = lines.find(line=>line.mine && line.i===m.i);
        if (item && !item.delivered) {
          item.delivered = true;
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
