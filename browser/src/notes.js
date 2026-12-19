import {groupFrames, readNote, snapshots, withdrawalProof} from "./spaces.js";
import {sha256} from "@noble/hashes/sha2.js";
import {bytesToHex} from "@noble/hashes/utils.js";

const encoder = new TextEncoder();
const version = note => bytesToHex(sha256(encoder.encode(
  JSON.stringify([note.root,note.log,[...note.ops].sort()]))));
const covers = (latest, prior) => latest.root === prior.root &&
  prior.log.every((hash, i) => latest.log[i] === hash) &&
  prior.ops.every(hash => latest.ops.includes(hash));

// Preserve the original prefix for an outstanding transfer. The verifier
// must accept the entire union, including author chains and encrypted payloads.
function joinDelta(base, incoming) {
  if (incoming.kind !== "delta" || incoming.v !== 2 ||
      Object.keys(incoming).join() !== "v,kind,root,controls,operations,envelopes,payloads" ||
      JSON.stringify(incoming.root) !== JSON.stringify(base.root)) return;
  for (const key of ["controls","envelopes"]) {
    if (!Array.isArray(incoming[key]) || (incoming[key].length &&
        JSON.stringify(incoming[key]) !== JSON.stringify(base[key]))) return;
  }
  const combined = {...base,kind:"delta"};
  for (const key of ["operations","payloads"]) {
    const rows = incoming[key];
    if (!Array.isArray(rows) || !rows.length || rows.length > 32 ||
        new Set(rows.map(r=>r?.id)).size !== rows.length) return;
    combined[key] = base[key].slice();
    for (const row of rows) {
      if (typeof row?.id !== "string") return;
      const prior = base[key].find(r=>r.id===row.id);
      if (!prior) combined[key].push(row);
      else if (JSON.stringify(row)!==JSON.stringify(prior)) return;
    }
  }
  return combined;
}

export function sharedNotes(documents, peer, recipient, authorized, open, write, notify, signer, room=()=>48000) {
  const assemble = snapshots(recipient, {cloud:true});
  const notes = new Map();
  const canWrite = signer?.canWriteNote ?? signer?.canWrite;
  // Only the local journal may supply a private key wrapper. Never take
  // ownership from a peer-provided frame or include local in a transfer.
  const read = (frame,draft,local=documents.find(d=>d.id===frame.root?.did)?.local) =>
    readNote(frame,peer,recipient,authorized,open,signer,draft,local);

  function show() {
    const visible = [];
    for (const entry of documents) {
      const note = notes.get(entry.id);
      if (!entry.pending && note && !note.revoked) visible.push({
        id:entry.id, ...(note.kind ? {kind:note.kind,rows:note.rows} : {text:note.text}),
        ...(entry.local ? {access:note.access} : {}),
        version:version(note), grant:note.grant, editor:note.editor,
        ...(entry.conflict ? {conflict:true} : {
          ...(canWrite && note.editable ? {editable:true} : {}),
          ...(entry.out ? {waiting:true} : {})
        })
      });
    }
    notify("chat:documents:" + JSON.stringify(visible));
  }

  // This receipt only confirms durable transport delivery. The worker
  // queues it until the dialog and ratchet commit together in IndexedDB.
  function receipt(wire) {
    if (wire.t === 28) write({t:5,b:"",i:wire.fid});
    else {
      const part = JSON.parse(wire.b);
      if (part.a === 1) write({t:5,b:"",i:"doca:" + part.tid});
    }
  }

  async function receive(wire) {
    let frame = assemble(wire);
    if (!frame || !["invite","snapshot","delta"].includes(frame.kind)) return false;
    // A native client can learn the owner's delegation from this hint.
    // The browser always uses the independently verified live contact.
    if (frame.ownerDocument!==undefined) {
      if (frame.editorDocument!==undefined || typeof frame.ownerDocument!=="string" ||
          !frame.ownerDocument.length || frame.ownerDocument.length>21848) return false;
      delete frame.ownerDocument;
    }
    const owned=documents.find(d=>d.id===frame.root?.did && d.local);
    if(owned){
      if(frame.kind==="invite" ||
          JSON.stringify(frame.controls)!==JSON.stringify(owned.frame.controls)) return false;
      // Device authority is checked against the live dialog, not this sidecar.
      if(frame.editorDocument!==undefined) {
        if(typeof frame.editorDocument!=="string") return false;
        delete frame.editorDocument;
      }
    }
    let note = await read(frame);
    // Never acknowledge a partial withdrawal proof as the full snapshot.
    const completeWithdrawal = note?.revoked && frame.operations?.length>0;
    if (!note) {
      // A stale device signature or unreadable ciphertext must not
      // suppress an independently verifiable withdrawal.
      const proof = withdrawalProof(frame,recipient);
      if (proof) {
        const denied = await read(proof);
        if (denied?.revoked) {
          note = denied;
          frame = proof;
        }
      }
    }
    const cached = documents.find(d=>d.id===frame.root?.did);
    const current = notes.get(cached?.id);
    // Native notes have one sequence per identity. Two devices signing the
    // same slot are a fork, not two independent inserts. Only flag it after
    // verifying each complete branch, and never let it mask a withdrawal.
    if (current && note && !note.revoked && cached.frame && current.root===note.root &&
        current.log.length===note.log.length && current.log.every((h,i)=>h===note.log[i]) &&
        frame.operations?.some(op=>op.author===recipient && cached.frame.operations.some(
          local=>local.author===recipient && local.seq===op.seq && local.apk!==op.apk))) {
      if(cached.conflict) return false;
      cached.conflict=true;
      show();
      return true;
    }
    let joined = false;
    if (current && cached.frame && !note?.revoked && (!note || (!covers(note,current) && !covers(current,note)))) {
      const union = joinDelta(cached.frame,frame);
      if (union) {
        frame = union;
        note = await read(frame);
        joined = true;
      }
    }
    if (!note) return false;
    const index = documents.findIndex(d => d.id === note.id);
    const previous = documents[index];
    const old = notes.get(note.id);
    const offer = frame.kind === "invite";
    if (!previous) {
      if (documents.length >= 8) return false;
    } else if (previous.revoked) {
      if (completeWithdrawal && note.root===previous.root && note.log.length===previous.count &&
          note.log.at(-1)===previous.last) {
        receipt(wire);
        return false;
      }
      // Only a signed extension of the withdrawn grant may replace it.
      if (note.root !== previous.root || note.log.length <= previous.count ||
          note.log[previous.count - 1] !== previous.last) return false;
    } else if (!old && note.revoked) {
      // The cached content may no longer open (e.g. an old device is
      // unavailable). The verified withdrawal must still extend its exact
      // owner chain. Never erase a later grant or a different root.
      const prior=previous.frame;
      if (!prior || JSON.stringify(frame.root)!==JSON.stringify(prior.root) ||
          frame.controls.length<=prior.controls.length ||
          !prior.controls.every((c,i)=>JSON.stringify(c)===JSON.stringify(frame.controls[i]))) return false;
    } else {
      if (!old || old.root !== note.root) return false;
      if (covers(old,note)) {
        // A delayed invite can make a newer snapshot visible only if the
        // recipient remained a member throughout this exact control chain.
        if (note.revoked || note.grant !== old.grant) return false;
        const activate = previous.pending && offer;
        if (activate) {
          delete previous.pending;
          show();
        }
        receipt(wire);
        return !!activate;
      }
      // A signed withdrawal takes precedence even if the
      // owner never received our last local operation.
      if (!covers(note,old) && !(note.revoked && note.log.length>old.log.length &&
          old.log.every((hash,i)=>note.log[i]===hash))) return false;
    }

    const next = documents.slice();
    const pending = !offer && (!old || previous.pending || old.grant !== note.grant);
    next[index < 0 ? next.length : index] = note.revoked ?
      {id:note.id,revoked:true,root:note.root,count:note.log.length,last:note.log.at(-1)} :
      {id:note.id,frame,...(pending ? {pending:true} : {})};
    if(owned) next[index].local=owned.local;
    // Merging an unrelated delta does not prove that the owner incorporated
    // our branch. Only a verified covering snapshot can resolve the warning.
    if (joined && previous.conflict && !note.revoked) next[index].conflict=true;
    if (joined && previous.out && !note.revoked) {
      Object.assign(next[index], {
        out:previous.out, outDocument:previous.outDocument,
        outLength:previous.outLength ?? previous.frame.operations.length,
      });
    }
    if (encoder.encode(JSON.stringify(next)).length > room()) return false;
    documents.splice(0,documents.length,...next);
    if (note.revoked) notes.delete(note.id);
    else notes.set(note.id,note);
    show();
    if (!note.revoked || completeWithdrawal) receipt(wire);
    // A withdrawal of a previously visible document is a change. Do not
    // mark an unknown, pending or already hidden document as unread.
    if (note.revoked) return !!previous && !previous.revoked && !previous.pending;
    return !pending || !!old && !previous.pending;
  }

  async function present() {
    if (!documents.length) return;
    notes.clear();
    for (const {frame,revoked} of documents) {
      if (revoked) continue;
      const note = await read(frame);
      if (note) notes.set(note.id,note);
    }
    show();
  }
  function confirm(id){
    if(typeof id!=="string") return false;
    const held=documents.find(d=>d.out===id);
    if(!held) return false;
    delete held.out;
    delete held.outDocument;
    delete held.outLength;
    show();
    return true;
  }

  async function append(input){
    if(!canWrite) return false;
    let request;
    try{request=JSON.parse(input);}catch{return false;}
    if(request?.create){
      if(!signer?.canWrite || documents.length>=8 || request.peer!==peer) return false;
      const created=await readNote(undefined,peer,recipient,authorized,open,signer,undefined,undefined,request.create);
      if(!created?.frame || !created.local) return false;
      const {frame,local}=created;
      const view=await read(frame,undefined,local);
      if(!view?.editable || documents.some(d=>d.id===view.id)) return false;
      const doc=signer.document?.();
      if(!doc?.length || doc.length>16384) return false;
      const outDocument=btoa(String.fromCharCode(...doc));
      const wire={...frame,ownerDocument:outDocument};
      if(encoder.encode(JSON.stringify(wire)).length>96000) return false;
      const wires=groupFrames(wire,peer,true);
      const out=wires.length===1 ? wires[0].fid : "doca:"+JSON.parse(wires[0].b).tid;
      const entry={id:view.id,frame,local,out,outDocument};
      if(encoder.encode(JSON.stringify([...documents,entry])).length>room()) return false;
      documents.push(entry);
      notes.set(view.id,view);
      show();
      return [{id:peer,receipt:out,packets:wires.map(w=>encoder.encode(JSON.stringify(w)))}];
    }
    const held=documents.find(d=>d.id===request?.id);
    const old=notes.get(request?.id);
    if(!old || !held?.frame || held.pending || held.revoked || held.conflict) return false;
    let frame=held.frame, local=held.local;
    // A lost receipt must never prevent revocation. Replace the old
    // transfer only after validating the new signed snapshot. Its receipt
    // has a different digest so a late ACK cannot clear the revocation.
    const retry=!!held.out && !(local && request.access==="revoke" && request.retry===undefined);
    if(retry){
      if(request.retry!==true || request.body!==undefined || request.access!==undefined) return false;
    }else if(request.access!==undefined){
      if(!signer?.canWrite || !local || request.version!==version(old) || request.body!==undefined ||
          !["editor","viewer","revoke"].includes(request.access)) return false;
      const change=await readNote(frame,peer,recipient,authorized,open,signer,undefined,local,undefined,request.access);
      if(!change?.frame || !change.local) return false;
      ({frame,local}=change);
    }else{
      if(!old.editable || request.version!==version(old) || typeof request.body!=="string" || !request.body.trim()) return false;
      frame=(await read(frame,request.body))?.delta;
      if(!frame) return false;
    }
    const updated=await read(frame,undefined,local);
    if(!updated || updated.revoked || !covers(updated,old) ||
        (request.access!==undefined && updated.access!==request.access)) return false;
    // Keep the exact public delegation with the pending transfer: regenerating
    // it after a login would change the content digest and receipt ID.
    let outDocument=retry ? held.outDocument : undefined;
    if(!outDocument && !(held.local && retry)){
      const doc=signer.document?.();
      if(!doc?.length || doc.length>16384) return false;
      outDocument=btoa(String.fromCharCode(...doc));
    }
    const transfer=retry && held.outLength ? {...frame,
      operations:frame.operations.slice(0,held.outLength),
      payloads:frame.payloads.slice(0,held.outLength),
    } : frame;
    // Older pending owner frames did not carry a delegation. Preserve
    // their original digest when retrying after an upgrade.
    const wire=held.local ? {...transfer,ownerDocument:outDocument} : {...transfer,editorDocument:outDocument};
    if(held.local && encoder.encode(JSON.stringify(wire)).length>96000) return false;
    const wires=groupFrames(wire,peer,true);
    const out=wires.length===1 ? wires[0].fid : "doca:"+JSON.parse(wires[0].b).tid;
    if(retry && held.out!==out) return false;
    const patch={frame,out,outDocument,outLength:retry ? held.outLength : undefined,...(local ? {local} : {})};
    const next=documents.map(d=>d===held ? {...d,...patch} : d);
    if(encoder.encode(JSON.stringify(next)).length>room()) return false;
    Object.assign(held,patch);
    notes.set(held.id,updated);
    show();
    return [{id:peer,receipt:out,packets:wires.map(w=>encoder.encode(JSON.stringify(w)))}];
  }
  return {present, receive, append, confirm};
}
