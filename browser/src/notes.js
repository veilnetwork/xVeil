import {readNote, snapshots} from "./spaces.js";

const encoder = new TextEncoder();
const covers = (latest, prior) => latest.root === prior.root &&
  prior.log.every((hash, i) => latest.log[i] === hash) &&
  prior.ops.every(hash => latest.ops.includes(hash));

// Only full owner frames enter this cache. Native delta messages currently
// include the complete signed history. An update can arrive before consent.
export function sharedNotes(documents, peer, recipient, authorized, open, write, notify) {
  const assemble = snapshots(recipient, {cloud:true});
  const notes = new Map();
  const read = frame => readNote(frame, peer, recipient, authorized, open);

  function show() {
    const visible = [];
    for (const entry of documents) {
      const note = notes.get(entry.id);
      if (!entry.pending && note?.text) visible.push({id:entry.id, text:note.text});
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
    const frame = assemble(wire);
    if (!frame || !["invite","snapshot","delta"].includes(frame.kind)) return false;
    const note = await read(frame);
    if (!note) return false;
    const index = documents.findIndex(d => d.id === note.id);
    const previous = documents[index];
    const old = notes.get(note.id);
    const offer = frame.kind === "invite";
    if (!previous) {
      if (documents.length >= 8) return false;
    } else if (previous.revoked) {
      // Only a signed extension of the withdrawn grant may replace it.
      if (note.root !== previous.root || note.log.length <= previous.count ||
          note.log[previous.count - 1] !== previous.last) return false;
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
      if (!covers(note,old)) return false;
    }

    const next = documents.slice();
    const pending = !offer && (!old || previous.pending || old.grant !== note.grant);
    next[index < 0 ? next.length : index] = note.revoked ?
      {id:note.id,revoked:true,root:note.root,count:note.log.length,last:note.log.at(-1)} :
      {id:note.id,frame,...(pending ? {pending:true} : {})};
    if (encoder.encode(JSON.stringify(next)).length > 48000) return false;
    documents.splice(0,documents.length,...next);
    if (note.revoked) notes.delete(note.id);
    else notes.set(note.id,note);
    show();
    if (!note.revoked) receipt(wire);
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
  return {present, receive};
}
