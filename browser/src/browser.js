import { publicationSession } from "./publication.js";
import { resumeChats } from "./resume-chats.js";
import { directRetries } from "./direct-retry.js";
import { manifest } from "./content.js";
import { deviceFiles } from "./device-files.js";
import { bytesToHex } from "@noble/hashes/utils.js";
import { deviceHistory } from "./device-sync.js";
import { readArchive } from "./files.js";
import { checkRecipients, linkGate } from "./link-gate.js";
import { cloudCatalog, library } from "./media.js";
import { webCalls } from "./web-calls.js";
import { contactId } from "./invite.js";
import { acceptLinkIssue, checkRecipientsAgainstVault, commitAll, journal, recentPeers } from "./journal.js";
import { conversation } from "./chat.js";
import { label, newest, query, seedPins, manualRoutes, trustedSeeds, savedSeeds } from "./discovery.js";

const relays = [
  "wss://relay.damus.io",
  "wss://nos.lol",
  "wss://relay.primal.net",
];
// Remaining destinations in veil_nostr::client::PUBLIC_RELAYS.
const fallbackRelays = [
  "wss://nostr.mom",
  "wss://nostr.oxtr.dev",
  "wss://offchain.pub",
  "wss://relay.snort.social",
];
// Dedicated login workers have no sessionStorage. Revalidate cached events
// (including the pinned node signature) before every reconnect.
const workerCache = new Map();
// This vault holds one profile. Bind the marker to its device key and to a
// separate AAD domain. Corruption is a storage error, never a fresh grant.
async function linkRevocation(db, credential, record = false) {
  const slot = "link-revoked.v1";
  const id = credential.identity_hex();
  const marker = record ? credential.seal_peer(id,slot) : undefined;
  if (record && !marker) throw Error("revocation");
  const saved = await new Promise((resolve,reject)=>{
    const tx = db.transaction("vault",record ? "readwrite" : "readonly");
    const store = tx.objectStore("vault");
    const req = record ? store.put(marker,slot) : store.get(slot);
    tx.oncomplete = () => resolve(req.result);
    tx.onabort = () => reject(Error("revocation"));
  });
  if (record) return true;
  if (saved === undefined) return false;
  if (!(saved instanceof Uint8Array) || credential.open_peer(saved,slot)!==id)
    throw Error("revocation");
  return true;
}
let protocol;
async function open(url, pin, session, progress) {
  protocol ??= import("./protocol/veil.js").then(async (module) => {
    await module.default();
    return module;
  });
  const { hello, check_hello_reply, Probe } = await protocol;
  if (session?.signal.aborted || session?.active) return false;
  const probe = session?.credential
    ? session.credential.session(pin, BigInt(Math.floor(Date.now()/1000)))
    : pin ? new Probe(pin) : null;
  const request = probe ? probe.start() : hello();
  return new Promise((resolve) => {
    let ws;
    try {
      ws = new WebSocket(url);
    } catch {
      probe?.free();
      return resolve(false);
    }
    let closed = false, active = false;
    const stop = () => finish(false);
    session?.signal.addEventListener("abort", stop, {once: true});
    // A socket may deliver the first packets, then silently stall. Only
    // attribute that timeout to this route, never to a parallel dial.
    let received = false;
    const timeout = () => finish(false, received ? "interrupted" : undefined);
    let timer = setTimeout(timeout, 8000);
    let publicationTimer, lookupTimer, linkTimer, activationRetry;
    let retriedLookup;
    const linked = session?.credential?.linked();
    let checked = !linked, checkingAgain = false;
    let linkUntil = Infinity;
    const gate = linkGate(checkLink, stop);
    function checkLink() {
      if (closed) return;
      clearTimeout(linkTimer);
      checkingAgain = true;
      // The node handshake already passed. A socket write failure here
      // interrupted the link lookup, it is not evidence against the node ID.
      let query;
      try { query = probe.check_link(); } catch { return stop(); }
      try { ws.send(query); } catch { return finish(false, "interrupted"); }
      linkTimer = setTimeout(timeout, 8000);
    }
    const local = linked && session.groupPin && globalThis.xveilDeviceHistory
      ? probe.enable_device_sync() : undefined;
    const owner = local && session.credential.identity_hex();
    let siblingLookup = false, group, retryGroupAt = 0;
    function lookupGroup() {
      if (!owner || closed || !active || lookupTimer || group || probe.link_pending() ||
          performance.now() < retryGroupAt) return;
      siblingLookup = true;
      ws.send(probe.find_contact(owner));
      lookupTimer = setTimeout(()=>sequence(cancelGroupLookup),8000);
    }
    function cancelGroupLookup(){
      if (!siblingLookup) return;
      siblingLookup = false;
      clearTimeout(lookupTimer);
      lookupTimer = undefined;
      probe.cancel_lookup();
      retryGroupAt = performance.now() + 5000;
    }
    function showSync(){
      session.notify("mirror-queue:"+(group?.view.pending() ?? 0));
    }
    function showMirrors(){
      showSync();
      const chats = group?.view.peers().map(id=>[id, group.view.messages(id)]) ?? [];
      session.notify("cloud-write:"+(group?.view.writable()?"ready":"locked"));
      session.notify("cloud:"+JSON.stringify(group?[...group.view.cloud(),...group.view.trash()]:[]));
      session.notify("mirrors:"+JSON.stringify(Object.fromEntries(chats)));
    }
    // A receipt can arrive before the signed device roster. Keep the intent
    // in the encrypted chat until we can commit both checkpoints together.
    let mirrorQueued = false;
    function scheduleMirrors() {
      if (mirrorQueued || !group || !linked ||
          ![...dialogs.values()].some(d=>d.chat.pendingMirrors().length)) return;
      mirrorQueued = true;
      sequence(()=>gate.enqueue(async ()=>{
        mirrorQueued = false;
        if (!group || !probe.select_siblings(now()) ||
            !probe.sibling_available(session.groupPin.subarray(64),now())) return;
        const changes=[], output=[];
        let remaining=8;
        for (const [peer,d] of dialogs) {
          const pending=d.chat.pendingMirrors();
          if (!pending.length || !usable(peer,d) || !probe.select_contact(peer,now())) continue;
          if (!probe.select_siblings(now())) break;
          let changed=false;
          for (const line of pending) {
            const copy=group.view.mirror(peer,line,probe.channel_public_key(),
              bytes=>probe.sign_device_mirror(bytes,now()));
            if (!copy) continue;
            for (const bytes of copy.packets)
              output.push(...probe.send_sibling(copy.source,bytes,now()));
            if (copy.cid) {
              line.mirrorSource=bytesToHex(copy.source);
              line.mirrorCid=copy.cid;
            }
            delete line.pendingMirror;
            changed=true;
            if (--remaining===0) break;
          }
          if (changed) {
            if (!probe.select_contact(peer,now())) throw Error("mirror contact expired");
            changes.push(d.history.prepare(d.chat.snapshot()));
          }
          if (!remaining) break;
        }
        if (!changes.length) return;
        if (!probe.select_siblings(now())) throw Error("mirror link expired");
        changes.push(group.history.prepare(group.view.snapshot()));
        await commitAll(session.db,changes);
        if (!closed) {
          showSync();
          for (const packet of output) ws.send(packet);
          if (!remaining) scheduleMirrors();
        }
      }));
    }
    // A verified link check runs on every reconnect and every ten seconds.
    // Retry from the device journal even when no direct chat is open.
    async function retryMirrors() {
      if (closed || !group || probe.link_pending() || !probe.select_siblings(now()) ||
          !probe.sibling_available(session.groupPin.subarray(64),now())) return;
      const copies=group.view.retries();
      if (!copies.length) return;
      for (const copy of copies) {
        for (const bytes of copy.packets)
          siblingFrames.push(...probe.send_sibling(copy.source,bytes,now()));
      }
      await flushSiblings();
    }
    const siblingFrames=[];
    let completedFile;
    function reportFile(event) {
      if (event?.mirrorFile) completedFile=event;
      else session.notify("mirror-file:failed");
    }
    async function readLocalCloud(cid,row=group.view.localFile(cid)) {
      if (!row || !probe.select_siblings(now())) return;
      const bytes=await group.history.readFile(row.slot);
      if (closed || !bytes || manifest(row.manifestName,bytes,row.id,row.modified,row.ps)?.id!==cid) return;
      return {bytes,name:row.manifestName,ps:row.ps,mid:row.id,mts:row.modified,cloud:true};
    }
    async function cloudMedia(action,body) {
      if(action==="cancelPreview") return group?.files.cancelPreview(body.request);
      const notify=result=>session.notify({target:"cloud",media:{request:body.request,...result}});
      const libraryRows=()=>group && probe.select_siblings(now()) && group.view.writable()
        ? cloudCatalog(group.view.cloud(),local) : [];
      const rows=libraryRows();
      if(action==="catalog") return notify({catalog:rows});
      const item=rows.find(row=>row.id===body.id);
      if(!item) return notify({preview:null});
      const [id,cid,source]=JSON.parse(item.id);
      const original=group;
      function present(file) {
        if(closed) return;
        const valid=file && original===group && libraryRows().some(row=>row.id===item.id);
        notify({preview:valid?{name:item.name,bytes:file.bytes}:null});
      }
      if(!item.remote) return present(await readLocalCloud(cid));
      const sent=group.files.request("cloud:"+id,cid,result=>{
        if(!result?.mirrorFile || result.source!==source) return present(null);
        // Recheck the delegation after a potentially slow remote pull.
        sequence(()=>gate.enqueue(()=>present(result.mirrorFile)));
      },body.request);
      if(!sent) return present(null);
      await flushSiblings();
    }
    async function readCloudNote(id) {
      const fail=()=>session.notify("cloud-note:failed");
      if(!group || !probe.select_siblings(now())) return fail();
      const original=group;
      const note=group.view.note(id);
      if(!note) return fail();
      const texts=[];
      async function next() {
        if(closed) return;
        if(group!==original || !probe.select_siblings(now()) ||
            group.view.note(id)?.version!==note.version) return fail();
        const row=note.heads[texts.length];
        if(!row) {
          const {name,parent}=note.heads[0];
          return session.notify("cloud-note:"+JSON.stringify({id,name,parent,texts,version:note.version}));
        }
        async function append(file) {
          if(closed) return;
          if(!file || file.bytes.length!==row.size) return fail();
          try { texts.push(new TextDecoder("utf-8",{fatal:true,ignoreBOM:true}).decode(file.bytes)); }
          catch { return fail(); }
          return next();
        }
        if(row.source===local) return append(await readLocalCloud(row.cid));
        const sent=group.files.request("cloud:"+id,row.cid,result=>{
          if(!result?.mirrorFile || result.source!==row.source) return fail();
          sequence(()=>gate.enqueue(()=>append(result.mirrorFile)));
        });
        if(!sent) return fail();
        await flushSiblings();
      }
      await next();
    }
    async function writeCloud(input,download) {
      const fail=()=>session.notify("cloud-write:failed");
      if (!group || !probe.select_siblings(now()) ||
          !probe.sibling_available(session.groupPin.subarray(64),now())) return fail();
      let request;
      try {
        const {parent,name,replace,data,folder,operation,text,version}=JSON.parse(input);
        if (operation==="note" && typeof text==="string" && !folder && data===undefined)
          request={parent,name,replace,operation,version,bytes:new TextEncoder().encode(text)};
        else if (folder===false && data===undefined && ["trash","restore","purge"].includes(operation))
          request={operation,replace};
        else if (folder===false && data===undefined && replace?.type==="file" &&
            ["rename","move"].includes(operation)) request={parent,name,replace,operation,metadata:true};
        else if (folder===true && data===undefined && (!replace || replace.type==="folder"))
          request={parent,name,replace,operation};
        else if (folder || operation!==undefined) return fail();
        else {
          if (typeof data!=="string" || !data || data.length>22369624) return fail();
          const raw=atob(data),bytes=new Uint8Array(raw.length);
          for(let i=0;i<raw.length;i++) bytes[i]=raw.charCodeAt(i);
          request={parent,name,replace,bytes};
        }
      } catch {return fail();}
      const {operation,replace}=request;
      if (operation==="purge") {
        if (!group.view.purge(replace)) return fail();
        await flushSiblings();
        if (!closed) {
          showMirrors();
          session.notify("cloud-write:purged");
        }
        return;
      }
      let copy;
      if (operation==="trash" || operation==="restore") {
        const restoring=operation==="restore";
        const item=restoring ? group.view.trashFile(replace) :
          group.view.cloud().find(r=>r.type==="file" && r.id===replace?.id && r.cid===replace.cid);
        if (!item || !item.source) return fail();
        let layout;
        if (restoring || item.source===local) {
          layout=restoring ? item : group.view.localFile(item.cid);
          if (!layout) return fail();
          request.bytes=await group.history.readFile(layout.slot);
          if (closed) return;
        } else if (!download) {
          // A remote-only item is never deleted until a verified undo copy
          // can be committed in the same transaction as the signed deletion.
          const peer="cloud:"+item.id;
          const ownerGroup=group;
          if (!group.files.request(peer,item.cid,result=>{
            if (!result?.mirrorFile || result.source!==item.source) return fail();
            sequence(()=>gate.enqueue(()=>ownerGroup===group ? writeCloud(input,result) : fail()));
          })) return fail();
          await flushSiblings();
          return;
        } else {
          layout={manifestName:download.mirrorFile.name,ps:download.ps};
          request.bytes=download.mirrorFile.bytes;
        }
        copy=group.view.recycle(request,request.bytes,layout,probe.channel_public_key(),
          bytes=>probe.sign_device_cloud(bytes,now(),!restoring));
        if (copy?.trashSlot) group.history.stageFile(copy.trashSlot,request.bytes);
      } else {
        copy=group.view.publish(request,probe.channel_public_key(),
          bytes=>probe.sign_device_cloud(bytes,now(),!!request.metadata));
      }
      if (!copy) return fail();
      if (copy.cid) group.history.stageFile(group.view.localFile(copy.cid).slot,request.bytes);
      for (const packet of copy.packets)
        siblingFrames.push(...probe.send_sibling(copy.source,packet,now()));
      await flushSiblings();
      if (!closed) {
        showMirrors();
        session.notify("cloud-write:saved");
      }
    }
    async function readMirroredFile(source,cid) {
      const cloud=await readLocalCloud(cid);
      if (cloud || closed) return cloud;
      for (const [peer,d] of dialogs) {
        const line=d.chat.mirroredFile(source,cid);
        if (!line || !usable(peer,d) || !probe.select_contact(peer,now())) continue;
        try {
          const file=await d.chat.preview(line.i);
          if (file && !closed) return {...file,mid:line.i,mts:line.s};
        } finally {
          if (!closed) probe.select_siblings(now());
        }
      }
    }
    function writeSibling(device,frame) {
      if (closed || !probe.sibling_available(device,now())) return false;
      const data=new TextEncoder().encode(JSON.stringify(frame));
      siblingFrames.push(...probe.send_sibling(device,data,now()));
      return true;
    }
    async function flushSiblings() {
      group.view.pruneFiles(slot=>group.history.stageFile(slot,null));
      await group.history.commit(group.view.snapshot());
      if (closed) return;
      for (const packet of siblingFrames.splice(0)) ws.send(packet);
      if (completedFile) {
        const {peer,cid,source}=completedFile;
        const current=group.view.messages(peer).find(r=>r.cid===cid && r.source===source);
        if (current) {
          const file=completedFile.mirrorFile;
          session.notify({mirrorFile:peer.startsWith("cloud:") && current.type==="file" ?
            {...file,name:current.name} : file});
        }
        else session.notify("mirror-file:failed");
        completedFile=undefined;
      }
      schedulePump();
    }
    async function readGroup(){
      if (!group || probe.link_pending()) return;
      if (!probe.select_siblings(now())) {
        if (group.files.active()) session.notify("mirror-file:failed");
        session.notify("cloud-write:locked");
        group.files.close();
        group = undefined;
        showMirrors();
        return;
      }
      let packet, received = false, changed = false;
      while ((packet=probe.take_sibling(now())) !== undefined) {
        received=true;
        // writeSibling stages ciphertext only. flushSiblings commits the
        // verified rows and session checkpoint before releasing any ACK.
        if(group.view.receive(packet,writeSibling)) changed=true;
        else group.files.receive(packet);
      }
      if(received) await flushSiblings();
      if(!closed && changed) {
        scheduleMirrors();
        showMirrors();
      }
    }
    let targetId, backgroundLookup, retryTimer;
    const lookupCooldown = new Map();
    const dialogs = new Map();
    let pending = "", pendingTimer;
    function refreshPending() {
      if (!active || !session.credential) return;
      const ids = probe.pending_senders().split(",").filter(id=>id!==owner).join(",");
      if (ids !== pending) {
        pending = ids;
        session.notify("pending:"+ids);
      }
      clearTimeout(pendingTimer);
      if (ids) pendingTimer = setTimeout(()=>sequence(refreshPending),1000);
    }
    const now = () => BigInt(Math.floor(Date.now()/1000));
    // Keep the transport AEAD counters in wire order while IndexedDB commits.
    let serial = Promise.resolve(), queued = 0;
    const frames = [], events = [];
    function storageFailure() {
      if (session?.credential && !session.signal.aborted) {
        globalThis.stopVeil();
        session.notify("storage");
      }
      stop();
    }
    function sequence(run) {
      if (closed) return;
      if (++queued > 128) return stop();
      serial = serial.then(async () => {
        queued--;
        // A suspended tab may resume with a pending action before its timer.
        // Reconnect and verify the link before processing queued work.
        if (!closed && performance.now() >= linkUntil) return stop();
        if (!closed) await run();
      }).catch(storageFailure);
    }
    function removeDialog(id) {
      dialogs.get(id)?.recipientGate.close();
      clearTimeout(dialogs.get(id)?.refreshTimer);
      dialogs.delete(id);
      probe.forget_contact(id);
    }
    function stale(id, reason = "changed") {
      // A retry must not silently reacquire a recipient the UI has asked
      // the person to verify again. The committed text stays in history.
      session.retries.cancelPeer(id);
      removeDialog(id);
      if (targetId === id) session.notify("lookup:"+reason);
    }
    function watch(id,dialog) {
      clearTimeout(dialog.refreshTimer);
      dialog.checking = false;
      dialog.multi = probe.multiple_devices(id);
      const interval = dialog.multi ? 10000 : 60000;
      dialog.until = performance.now() + interval + 8000;
      dialog.recipientGate ??= linkGate(()=>{
        if (dialogs.get(id)!==dialog || closed) return;
        clearTimeout(dialog.refreshTimer);
        dialog.checking = true;
        try { ws.send(probe.refresh_contact(id)); }
        catch { return stop(); }
        dialog.refreshTimer = setTimeout(()=>sequence(()=>{
          if (dialogs.get(id)===dialog && dialog.checking) stale(id);
        }),8000);
      },()=>stale(id));
      dialog.refreshTimer = setTimeout(()=>sequence(dialog.recipientGate.check),interval);
    }
    // Never let an earlier background refresh release a later user send.
    // Wait outside the socket queue, then recheck our own link if needed.
    const sendLimit = 65536;
    function dispatch(target,action,body,run,background=false) {
      sequence(()=>{
        const original=dialogs.get(target);
        const selection=session.selection;
        const fail=()=>{
          if (!background && !closed && session.selection===selection) session.notify("chat:failed");
        };
        const community=action==="manageChannel" || action==="groupReaction" || action==="channel" || action==="post";
        const targets=community ? original?.chat.communityRecipients(body,action) : [target];
        if (!targets?.includes(target)) return fail();
        const recipients=targets.map(id=>[id,dialogs.get(id)]);
        if (recipients.some(([id,d])=>!d || !usable(id,d))) return fail();
        const checked=async ()=>{
          // Wait before mutating a draft or advancing any ratchet. The
          // previous committed batch may still be draining to the socket.
          const deadline=performance.now()+5000;
          while (!closed && !localOnly && ws.bufferedAmount>sendLimit) {
            if (performance.now()>=deadline) return fail();
            await new Promise(resolve=>setTimeout(resolve,20));
          }
          if (closed) return;
          if (performance.now()>=linkUntil) return stop();
          if (!background && session.selection!==selection) return;
          // Even a valid refresh must not authorize a replacement dialog.
          if (recipients.some(([id,d])=>dialogs.get(id)!==d || !usable(id,d))) return fail();
          return run();
        };
        const localOnly=["catalog","preview","save","archive"].includes(action);
        const gates=localOnly ? [] : recipients.filter(([,d])=>d.multi).map(([,d])=>d.recipientGate);
        return checkRecipients(gates,()=>linked ? gate.enqueue(checked) : checked(),fail);
      });
    }
    function scheduleDirectRetries() {
      if (closed || retryTimer || (!session.retries.size && !session.resume.size)) return;
      retryTimer=setTimeout(()=>sequence(()=>{
        retryTimer=undefined;
        let refresh;
        const entry=session.retries.next(({peer,id})=>{
          if (peer===targetId && dialogs.get(peer)?.chat.pendingText(id)) refresh=dialogs.get(peer);
        });
        if (refresh) {
          const start=events.length;
          refresh.chat.refreshLines();
          for (const event of events.splice(start)) session.notify(event);
        }
        if (entry) {
          const {peer,id}=entry;
          const d=dialogs.get(peer);
          if (!d) {
            if (!lookupTimer && !probe.link_pending() && dialogs.size < probe.dialog_capacity() &&
                performance.now() >= (lookupCooldown.get(peer) ?? 0)) {
              lookupCooldown.set(peer,performance.now()+10000);
              startLookup(peer,true);
            }
          } else if (!d.chat.pendingDelivery(id)) {
            session.retries.reconcile(peer,d.chat);
          } else if (session.retries.claim(entry)) {
            dispatch(peer,"message",null,async()=>{
              if (!session.retries.current(entry) || dialogs.get(peer)!==d || !probe.select_contact(peer,now())) return;
              if (id.startsWith("doc:") || id.startsWith("doca:")) {
                const packets=await d.chat.retryDocument(id);
                if (!packets || closed) return;
                for (const packet of packets) if (!send(peer,packet)) return stop();
                await flush(peer,d);
              } else if (d.chat.retryDelivery(id)) await flush(peer,d);
            },true);
          }
        }
        // The probe has one lookup slot. Explicit selection, device sync
        // and committed outgoing retries take priority over quiet chats.
        if (!closed && session.resume.size && !lookupTimer && !probe.link_pending()) {
          const peer=session.resume.next(dialogs.size < probe.dialog_capacity(),targetId,lookupCooldown,pending);
          if (peer) startLookup(peer,true);
        }
        scheduleDirectRetries();
      }),500);
    }
    function usable(id,dialog) {
      if (performance.now() < dialog.until) return true;
      stale(id);
      return false;
    }
    let pumpTimer;
    function schedulePump() {
      if(closed || pumpTimer || (!group?.files.active() && ![...dialogs.values()].some(d=>d.chat.active()))) return;
      pumpTimer=setTimeout(()=>sequence(async()=>{
        pumpTimer=undefined;
        if(group?.files.active() && !probe.link_pending() && probe.select_siblings(now())) {
          await group.files.pump();
          if(siblingFrames.length) await flushSiblings();
        }
        for(const [id,d] of dialogs){
          if(closed) return;
          if (!d.chat.active() || !usable(id,d)) continue;
          if (!probe.select_contact(id,now())) {
            stale(id,"expired");
            continue;
          }
          if(await d.chat.pump()) await flush(id,d);
        }
        schedulePump();
      }),40);
    }
    async function flush(id, {history,chat}, changed=false, retryId) {
      await history.commit(chat.snapshot(),changed && id!==targetId);
      if (retryId) {
        session.retries.track(id,retryId);
        scheduleDirectRetries();
      }
      releaseFrames(id,changed);
    }
    function releaseFrames(id,changed){
      if (closed) return;
      const dialog=dialogs.get(id);
      if (dialog && session.retries.size) session.retries.reconcile(id,dialog.chat);
      for (const packet of frames.splice(0)) ws.send(packet);
      schedulePump();
      const updates = events.splice(0);
      if (id === targetId) {
        for (const event of updates) session.notify(event);
      } else if (changed) {
        session.notify("unread:"+id);
      }
    }
    // A single transport cipher covers all chats. The serial queue holds
    // the selected WASM peer through decryption, checkpoint and ACK.
    // A member sends directly, but the verified epoch and group history
    // belong to the owner's dialog. Restore the sender before sealing ACKs.
    const routed=new Map();
    async function route(sender,gid,bundle){
      const owners=[...dialogs].filter(([id,d])=>id!==sender &&
        d.chat.ownsSpace(gid) && performance.now()<d.until);
      if(owners.length!==1) return;
      const [owner,d]=owners[0];
      const start=events.length;
      try{
        if(!probe.select_contact(owner,now())) return;
        const changed=await d.chat.applyDelta(bundle);
        if(changed){
          const change=d.history.prepare(d.chat.snapshot(),owner!==targetId);
          routed.set(owner,{change,updates:events.splice(start)});
        }
        if(changed!==undefined && bundle.cke!==undefined){
          return {changed,granted:d.chat.hasGrants(gid,bundle)};
        }
        return changed;
      } finally {
        if(!probe.select_contact(sender,now())) throw Error("sender expired");
      }
    }
    async function drain() {
      if (!dialogs.size) return;
      for (const id of probe.pending_senders().split(",")) {
        const dialog = dialogs.get(id);
        if (!dialog || !usable(id,dialog) || !probe.select_contact(id,now())) continue;
        let message, received = false, changed = false;
        while ((message = probe.take_direct(now())) !== undefined) {
          if (await dialog.chat.receive(message)) changed = true;
          received = true;
        }
        if(routed.size){
          const changes=[dialog.history.prepare(dialog.chat.snapshot(),changed && id!==targetId)];
          for(const {change} of routed.values()) changes.push(change);
          await commitAll(session.db,changes);
          if(closed) return;
          releaseFrames(id,changed);
          for(const [owner,{updates}] of routed){
            if(owner===targetId){
              for(const event of updates) session.notify(event);
            } else session.notify("unread:"+owner);
          }
          routed.clear();
        } else if (received) await flush(id,dialog,changed);
        if (closed) return;
      }
    }
    function send(target, bytes) {
      if (closed || !active || !session.credential ||
          !(bytes instanceof Uint8Array) || bytes.length > 6144 ||
          ws.bufferedAmount > sendLimit) return false;
      try {
        frames.push(...probe.send_direct(target, bytes, now()));
      } catch {
        stop();
        return false;
      }
      return true;
    }
    function clearDialogLookup() {
      targetId = undefined;
      // The background roster lookup has no dependency on the chat UI.
      if (siblingLookup || !lookupTimer) return;
      backgroundLookup = undefined;
      clearTimeout(lookupTimer);
      clearTimeout(activationRetry);
      lookupTimer = undefined;
      probe.cancel_lookup();
    }
    function find(id) {
      if (closed || !active || !session.credential) return;
      clearDialogLookup();
      if (!/^[0-9a-f]{64}$/i.test(id) || id.toLowerCase()===owner)
        return session.notify("lookup:badid");
      cancelGroupLookup();
      targetId = id.toLowerCase();
      startLookup(targetId,false);
    }
    function startLookup(peer,background) {
      try {
        if (background) backgroundLookup=peer;
        else removeDialog(peer);
        if (dialogs.size >= probe.dialog_capacity()) {
          const oldest = dialogs.keys().next().value;
          removeDialog(oldest);
        }
        ws.send(probe.find_contact(peer));
        const ticket = lookupTimer = setTimeout(() => sequence(()=>{
          if (lookupTimer!==ticket) return;
          lookupTimer = undefined;
          backgroundLookup = undefined;
          probe.cancel_lookup();
          if (background) session.resume.failed(peer);
          else session.notify("lookup:timeout");
        }), 8000);
      } catch {
        stop();
      }
    }
    function publish() {
      if (closed || !active || publicationTimer || !session.credential) return;
      try {
        ws.send(probe.publish(BigInt(Math.floor(Date.now()/1000))));
        publicationTimer = setTimeout(() => {
          publicationTimer = undefined;
          probe.cancel_publication();
          session.publication.finish(session, false);
        }, 8000);
      } catch {
        stop();
      }
    }
    function heartbeat() {
      if (closed) return;
      if (probe.awaiting_ack() || ws.readyState !== WebSocket.OPEN) return stop();
      try {
        ws.send(probe.ping());
        timer = setTimeout(timeout, 12000);
      } catch {
        stop();
      }
    }
    function finish(ok, reason) {
      if (closed) return;
      if (!active && !ok && received) {
        if (reason==="interrupted") progress.interrupted = true;
        else progress.unverified = true;
      }
      closed = true;
      if (active && !session.signal.aborted) session.resume.disconnected(dialogs,probe.dialog_capacity());
      group?.files.close();
      gate.close();
      clearTimeout(linkTimer);
      for (const dialog of dialogs.values()) {
        clearTimeout(dialog.refreshTimer);
        dialog.recipientGate.close();
      }
      clearTimeout(pumpTimer);
      clearTimeout(retryTimer);
      clearTimeout(pendingTimer);
      clearTimeout(lookupTimer);
      clearTimeout(activationRetry);
      clearTimeout(publicationTimer);
      session?.signal.removeEventListener("abort", stop);
      if (session) session.pending.delete(stop);
      probe?.free();
      clearTimeout(timer);
      ws.onmessage = ws.onopen = ws.onerror = ws.onclose = null;
      ws.close();
      resolve(ok);
      if (active && !session.signal.aborted) session.disconnected(reason);
    }
    if (session) {
      if (session.active) return stop();
      session.pending.add(stop);
    }
    ws.binaryType = "arraybuffer";
    ws.onopen = () => {
      progress.opened = true;
      try { ws.send(request); } catch { stop(); }
    };
    const buffer = new Uint8Array(65560);
    let used = 0;
    ws.onmessage = ({ data }) => sequence(async () => {
      received = true;
      if (
        !(data instanceof ArrayBuffer) ||
        !data.byteLength ||
        data.byteLength > buffer.length - used
      )
        return finish(false);
      if (probe) {
        try {
          const waiting = probe.awaiting_ack();
          const handshake = !probe.confirmed();
          let output;
          try {
            output = probe.receive(new Uint8Array(data), BigInt(Math.floor(Date.now()/1000)));
          } catch {
            // Only a failed response to our authenticated lookup rejects a link.
            // A broken stream during a check must reconnect and check again.
            if (linked && probe.link_rejected()) {
              if (probe.link_revoked()) {
                // Invalidate every pending operation before yielding to IDB.
                // Report the permanent denial only after the commit finishes.
                globalThis.stopVeil();
                try { await linkRevocation(session.db,session.credential,true); }
                catch { return session.notify("storage"); }
                return session.notify("revoked");
              }
              session.linkRejected = session.rejected = true;
              if (active) {
                globalThis.stopVeil();
                session.notify("delegation");
                return;
              }
            } else if (handshake && session?.credential) {
              session.rejected = true;
            }
            return finish(false);
          }
          // Transport receipts have no chat ID. Only a peer's t:5 can
          // confirm an individual message or stop its scheduled retries.
          probe.take_delivered();
          const refreshChecks = probe.take_recipient_checks();
          if (refreshChecks) {
            let blocked;
            try { blocked = await checkRecipientsAgainstVault(session.db,session.credential,refreshChecks); }
            catch { return storageFailure(); }
            if (closed) return;
            for (const peer of blocked) if (dialogs.has(peer)) stale(peer);
          }
          // Consume invalidations on this frame, before releasing queued
          // operations. A later file transfer must never reopen that chat
          // or remove a replacement verified after the original failure.
          if (active) {
            const amended = probe.take_amended();
            if (amended) for (const id of amended.split(",")) {
              if (dialogs.has(id)) stale(id);
            }
          }
          if (probe.wants_reconnect()) return finish(false);
          if (output.length) {
            try { ws.send(output); } catch { return finish(false, "interrupted"); }
          }
          if (linked && probe.confirmed()) {
            if (!linkTimer) {
              gate.check();
              return;
            }
            if (!probe.link_pending() && (!checked || checkingAgain)) {
              // A different tab may already have observed a revocation.
              let revoked;
              try { revoked = await linkRevocation(session.db,session.credential); }
              catch { return storageFailure(); }
              if (closed) return;
              if (revoked) {
                globalThis.stopVeil();
                return session.notify("revoked");
              }
              let fresh;
              try {
                fresh = await acceptLinkIssue(session.db, session.credential, probe.verified_link_issue());
              } catch { return storageFailure(); }
              if (closed) return;
              if (!fresh) {
                globalThis.stopVeil();
                return session.notify("staleLink");
              }
              checked = true;
              linkUntil = performance.now() + 18000;
              checkingAgain = false;
              clearTimeout(linkTimer);
              linkTimer = setTimeout(()=>sequence(gate.check),10000);
              // Recheck clock-deferred events once per verified refresh, before
              // admitting writes and without repeating work per incoming frame.
              if (group && probe.select_siblings(now()) && group.view.refreshCloud()) {
                await flushSiblings();
                if (closed) return;
                showMirrors();
              }
              await gate.verified();
              await retryMirrors();
              lookupGroup();
              if (closed) return;
            }
            if (!checked) return;
          }
          for (const [id,dialog] of dialogs) {
            if (!dialog.checking || probe.refreshing(id)) continue;
            if (probe.select_contact(id,now())) {
              watch(id,dialog);
              await dialog.recipientGate.verified();
              if (closed) return;
            } else stale(id);
          }
          if (lookupTimer) {
            let found = probe.take_contact(now());
            const checks = probe.take_recipient_checks();
            if (checks) {
              let blocked;
              try { blocked = await checkRecipientsAgainstVault(session.db,session.credential,checks); }
              catch { return storageFailure(); }
              if (closed) return;
              if (blocked.size) {
                probe.cancel_lookup();
                for (const peer of blocked) session.retries.cancelPeer(peer);
                found = "changed";
              }
            }
            if (found==="activating") {
              // No key was accepted. Repeat the entire lookup once inside
              // its original deadline, without changing any clock.
              const ticket=lookupTimer;
              const id=siblingLookup ? owner : backgroundLookup ?? targetId;
              if (id && retriedLookup!==ticket) {
                retriedLookup=ticket;
                clearTimeout(activationRetry);
                activationRetry=setTimeout(()=>sequence(()=>{
                  if (lookupTimer===ticket && id===(siblingLookup ? owner : backgroundLookup ?? targetId))
                    ws.send(probe.find_contact(id));
                }),4000);
                found=undefined;
              } else found="certificate";
            }
            if (found === undefined) {
              const next = probe.next_lookup();
              if (next.length) ws.send(next);
            } else {
              clearTimeout(lookupTimer);
              lookupTimer = undefined;
              if (siblingLookup) {
                siblingLookup = false;
                retryGroupAt = performance.now()+5000;
                if (/^[0-9a-f]{64}$/.test(found) && probe.select_siblings(now())) {
                  const history = await journal(session.db,probe,now,session.credential,owner,true);
                  if(closed) return;
                  const view = deviceHistory(session.groupPin,local,owner,
                    key=>probe.sibling_author(key,now()),history.saved);
                  const files=deviceFiles(view,bytesToHex(session.groupPin.slice(0,32)),
                    local,probe.channel_public_key(),
                    (...args)=>probe.sign_sibling_request(...args,now()),writeSibling,reportFile,{owner,readMirroredFile,
                      active:key=>!closed && probe.sibling_author(key,now())});
                  group = {history,view,files};
                  await retryMirrors();
                  scheduleMirrors();
                  showMirrors();
                }
              } else {
              const background=!!backgroundLookup;
              const peer=backgroundLookup ?? targetId;
              backgroundLookup=undefined;
              if (/^[0-9a-f]{64}$/.test(found) && probe.direct_ready(BigInt(Math.floor(Date.now()/1000)))) {
                try {
                  const history = await journal(session.db, probe, now, session.credential, peer);
                  if (closed) return;
                  const chat = conversation(peer, send, e => events.push(e), history.saved,history,
                    session.credential.identity_hex(),(peer,key)=>probe.active_contact_signer(peer,key,now()),blob=>probe.open_group_key(blob,now()),{
                      openCloud:blob=>probe.open_cloud_key(blob,now()),
                      route,
                      retrying:id=>session.retries.has(id),
                      mirror:owner && session.groupPin.subarray(64).some(Boolean) ? scheduleMirrors : undefined,
                      available:id=>{
                        const d=dialogs.get(id);
                        return d?.chat.accepted && performance.now()<d.until;
                      },
                      openChannel:(issuer,blob,doc)=>probe.open_channel_key(issuer,blob,doc,now()),
                      member:(author,key,doc)=>probe.channel_member_signer(author,key,doc,now()),
                      // Only the pinned local roster may vouch for a sibling.
                      sibling:key=>session.credential.linked() &&
                        probe.channel_member_signer(session.credential.identity_hex(),key,new Uint8Array(),now()),
                      canWrite:!session.credential.linked(),
                      canWriteChannel:true,
                      canWriteNote:true,
                      pk:probe.channel_public_key(),
                      signNote:data=>probe.sign_note_edit(data,now()),
                      signOwner:data=>probe.sign_cloud_owner(data,now()),
                      sealDocument:(id,data)=>probe.seal_cloud_key(id,data,now()),
                      localDocument:(id,data,seal)=>probe.local_cloud_key(id,data,seal,now()),
                      signPublicReaction:data=>probe.sign_public_reaction(data,now()),
                      signReaction:data=>probe.sign_group_reaction(data,now()),
                      signPublicComment:data=>probe.sign_public_comment(data,now()),
                      signChannelControl:data=>probe.sign_channel_control(data,now()),
                      signPost:data=>probe.sign_space_publication(data,now()),
                      sign:data=>probe.sign_channel_message(data,now()),
                      // A content request is signed over its own canonical bytes with
                      // no channel-message prefix, so it needs its own entry point.
                      signRequest:data=>probe.sign_content_request(data,now()),
                      // The canonical bytes come from the same wasm module, so the
                      // conversation never assembles them itself.
                      requestBytes:(gid,cid,requester,nonce,ts,ch,ep)=>probe.space_request(gid,cid,nonce,ts,ch,ep),
                      document:()=>probe.channel_document(now())
                    });
                  if (!background) await history.markRead();
                  if (closed) return;
                  const dialog = {chat,history};
                  lookupCooldown.delete(peer);
                  dialogs.set(peer,dialog);
                  watch(peer,dialog);
                  scheduleMirrors();
                } catch { return storageFailure(); }
              }
              const chat = dialogs.get(peer)?.chat;
              if (chat) session.resume.verified(peer);
              else {
                probe.forget_contact(peer);
                if (background) session.resume.failed(peer);
              }
              if (!background) session.notify("lookup:" + found);
              if (chat) {
                // Restore signed community and document state before any
                // checkpoint, even when the dialog remains off screen.
                await chat.present();
                if(closed)return;
                const initial = events.splice(0);
                if (!background) for (const event of initial) session.notify(event);
              }
              }
            }
          }
          try { await readGroup(); if (closed) return; await drain(); } catch { return storageFailure(); }
          if (closed) return;
          refreshPending();
          const readback = probe.take_readback();
          if (readback !== undefined && publicationTimer) {
            clearTimeout(publicationTimer);
            publicationTimer = undefined;
            if (session.publication.finish(session, readback)) lookupGroup();
          }
          if (probe.confirmed()) {
            if (!session) return finish(true);
            if (!active) {
              if (linked) {
                clearTimeout(timer);
                timer = setTimeout(() => sequence(heartbeat), 20000);
              }
              active = session.active = true;
              session.route = {pin, url};
              scheduleDirectRetries();
              lookupGroup();
              // Manual publication and automatic mailbox rotation both need
              // fresh authority, even when the periodic refresh is suspended.
              session.publish = () => sequence(() => linked ? gate.enqueue(publish) : publish());
              // Advance the selection only inside the serialized worker queue.
              // A previous journal commit may still be releasing UI events.
              session.find = (id,selection) => sequence(() => {
                session.selection=selection;
                find(id);
              });
              session.clearSelection = selection => sequence(() => {
                session.selection=selection;
                clearDialogLookup();
              });
              session.send = (target, action, body) => action==="cloudWrite" && linked
                ? sequence(()=>gate.enqueue(()=>target===owner ? writeCloud(body) : session.notify("cloud-write:failed")))
                : action==="readNote" && linked
                ? sequence(()=>gate.enqueue(()=>target===owner ? readCloudNote(body) : session.notify("cloud-note:failed")))
                : target==="cloud" && linked && ["catalog","preview","cancelPreview"].includes(action)
                ? sequence(()=>gate.enqueue(()=>cloudMedia(action,body)))
                : action==="trashDownload" && linked
                ? sequence(()=>gate.enqueue(async ()=>{
                    const fail=()=>session.notify("mirror-file:failed");
                    if (!group || target!==owner || !probe.select_siblings(now())) return fail();
                    let entry;
                    try { entry=group.view.trashFile(JSON.parse(body)); }
                    catch { return fail(); }
                    if (!entry) return fail();
                    const file=await readLocalCloud(entry.cid,entry);
                    if (closed) return;
                    if (!file || !probe.select_siblings(now()) || !group?.view.trashFile(entry)) return fail();
                    session.notify({mirrorFile:{name:entry.name,bytes:file.bytes}});
                  }))
                : action==="mirrorFile" && linked
                ? sequence(()=>gate.enqueue(async ()=>{
                    const row=target.startsWith("cloud:") &&
                      group?.view.messages(target).find(r=>r.cid===body && r.source===local);
                    if (row && probe.select_siblings(now())) {
                      const file=await readLocalCloud(body);
                      if (closed) return;
                      return session.notify(file ? {mirrorFile:{name:row.name,bytes:file.bytes}} : "mirror-file:failed");
                    }
                    if (!group || !probe.select_siblings(now()) || !group.files.request(target,body))
                      return session.notify("mirror-file:failed");
                    await flushSiblings();
                  }))
                : dispatch(target,action,body,async () => {
                const dialog = dialogs.get(target);
                if (target !== targetId || !dialog || (action === "archive" && !linked)) return session.notify("chat:failed");
                if (!usable(target,dialog)) return;
                if (!probe.select_contact(target,now())) {
                  removeDialog(target);
                  return session.notify("lookup:expired");
                }
                if(action==="catalog" || action==="preview"){
                  const result=action==="catalog" ? {catalog:dialog.chat.catalog()} :
                    {preview:await dialog.chat.preview(body.id)};
                  if(!closed) session.notify({media:{request:body.request,...result},target});
                  return;
                }
                if(action==="fetchReference"){
                  // Asking is not receiving: report only whether the ask was sent.
                  const sent=await dialog.chat.fetchReference(body.cid,body.gid,body.channelId,body.epoch);
                  if (sent) await flush(target,dialog);
                  if(!closed) session.notify("reference:"+(sent?"sent":"refused")+":"+body.request);
                  return;
                }
                if(action==="save"){
                  const file=await dialog.chat.save(body);
                  if(file && !closed) session.notify({file,target});
                  else if(!closed) session.notify("chat:failed");
                  return;
                }
                if(action==="manageChannel" || action==="groupReaction" || action==="channel" || action==="note" || action==="post"){
                  const deliveries=action==="manageChannel" ? await dialog.chat.manageChannel(body) :
                    action==="groupReaction" ? await dialog.chat.react(body) :
                    action==="post" ? await dialog.chat.publish(body) :
                    action==="note" ? await dialog.chat.appendNote(body) : await dialog.chat.reply(body);
                  if(!deliveries) return session.notify("chat:failed");
                  const changes=[];
                  for(const {id,packets} of deliveries){
                    const d=dialogs.get(id);
                    if(!d?.chat.accepted || !usable(id,d) || !probe.select_contact(id,now()))
                      return stop();
                    for(const bytes of packets){
                      if(!send(id,bytes)) return stop();
                    }
                    changes.push(d.history.prepare(d.chat.snapshot()));
                  }
                  await commitAll(session.db,changes);
                  if (action==="note" && !closed) {
                    for (const {id,receipt} of deliveries) session.retries.track(id,receipt);
                    scheduleDirectRetries();
                  }
                  return releaseFrames(target,false);
                }
                if (action==="resendText") {
                  if (session.retries.has(body)) return;
                  if (!dialog.chat.retryText(body)) return session.notify("chat:failed");
                  await flush(target,dialog,false,body);
                  if (!closed && target===targetId) {
                    dialog.chat.refreshLines();
                    for (const event of events.splice(0)) session.notify(event);
                  }
                  return;
                }
                if (!dialog.chat.action(target, action, body)) return session.notify("chat:failed");
                await flush(target,dialog,false,action==="message" ? dialog.chat.lastTextId() :
                  action==="request" ? dialog.chat.lastRequestId() : undefined);
              });
              session.pending.delete(stop);
              for (const cancel of session.pending) cancel();
              resolve(true);
            }
            if (waiting && !probe.awaiting_ack()) {
              clearTimeout(timer);
              timer = setTimeout(() => sequence(heartbeat), 20000);
            }
          }
        } catch {
          finish(false);
        }
        return;
      }
      buffer.set(new Uint8Array(data), used);
      used += data.byteLength;
      if (used < 24) return;
      const result = check_hello_reply(buffer.subarray(0, used), request);
      if (result !== 0) finish(result === 1);
    });
    ws.onerror = ws.onclose = () => {
      if (!active && received) return finish(false, "interrupted");
      finish(false);
    };
  });
}

async function connect(name, key, manual, pin = "", session, fallback = false) {
  // Report the furthest stage reached by any candidate. An upgraded tunnel
  // with no incoming frames says nothing about the identity of the node.
  const progress = {opened:false, interrupted:false, unverified:false};
  const dial = url => open(url, pin, session, progress);
  const failure = () => progress.unverified ? "unverified" :
    progress.interrupted ? "interrupted" : progress.opened ? "silent" : "offline";
  const triedManual = new Set();
  if (manual) {
    const {routes,error}=manualRoutes(manual,pin,session?.previousRoute);
    if (error) return error;
    if ((session?.credential || fallback) && !routes[0].pin) return "badpin";
    if (fallback) {
      try { label(name,key); } catch { return "invalid"; }
    }
    for (const route of routes) {
      if (session?.signal.aborted || session?.linkRejected) break;
      triedManual.add(route.url);
      if (await open(route.url,route.pin,session,progress))
        return route.pin ? "verified" : new URL(route.url).host;
    }
    if (session?.signal.aborted || session?.linkRejected) return failure();
    if (session && (routes.length>1 || fallback)) session.rejected=false;
    if (!fallback) return failure();
  }
  const pins = seedPins(pin);
  if (!pins) return "badpin";
  pin = pins[0] ?? "";
  let d;
  try {
    d = label(name, key);
  } catch {
    return "invalid";
  }
  if (manual || pins.length > 1) {
    // Resolve once, without sending the trusted IDs to any Nostr relay.
    // Keep at most one authenticated session in flight. A linked device must
    // never try another node to override an explicit revocation.
    const cacheKey = "veil." + d + "." + pins.join(".");
    const replies = await Promise.allSettled([...relays, ...fallbackRelays].map(r =>
      query(r, d, 4500, session?.signal, pins)));
    if (session?.signal.aborted) return "offline";
    const records = replies.flatMap(r => r.value?.events ?? []);
    const merged = await savedSeeds(session,d,pins,[...records,...(workerCache.get(cacheKey) ?? [])]);
    if (session?.signal.aborted) return "offline";
    const candidates = trustedSeeds(merged,d,pins,session?.previousRoute);
    if (session) workerCache.set(cacheKey, candidates.map(c => c.event));
    // A failed manual connection is more informative than empty fallback relays.
    if (!candidates.length && manual) return failure();
    if (!candidates.length) return replies.some(r => r.value?.complete) ? "empty" : "relays";
    for (const candidate of candidates) {
      if (session?.signal.aborted || session?.linkRejected) break;
      // Previous timeouts may have consumed the remaining lifetime, or a
      // concurrent check may already have seen a replacement for this node.
      if (triedManual.has(candidate.event.content) ||
          !newest([candidate.event], d, candidate.pin).length) continue;
      if (await open(candidate.event.content, candidate.pin, session, progress)) return "verified";
    }
    // A bad handshake on one route cannot disable retries on the others.
    // Only an authenticated link rejection is terminal across all pins.
    if (session && !session.linkRejected) session.rejected = false;
    return failure();
  }
  const required = session?.credential ? pin : "";
  if (session?.credential && !required) return "badpin";
  const cacheKey = "veil." + d + (required ? "."+required : "");
  let cache = [];
  try {
    const stored = required ? workerCache.get(cacheKey) : JSON.parse(sessionStorage.getItem(cacheKey));
    if (Array.isArray(stored)) cache = newest(stored.slice(0, 16), d, required, pin);
  } catch {}
  // After a disconnect, resolve the newest signed address before dialing.
  // An old tunnel can still accept sockets after its replacement was announced.
  const tried = session?.reconnecting ? undefined : cache[0]?.content;
  if (tried && await dial(tried))
    return pin ? "verified" : new URL(tried).host;
  if (session?.signal.aborted || session?.linkRejected) return "offline";
  // A stale primary may still advertise a reachable old tunnel. Consult
  // every publisher destination before selecting a replacement on reconnect.
  const waves = session?.reconnecting
    ? [[...relays, ...fallbackRelays]] : [relays, fallbackRelays];
  const attempted = new Set(tried ? [tried] : []);
  let answered = false;
  for (const sources of waves) {
    const replies = await Promise.allSettled(sources.map(r =>
      query(r, d, 4500, session?.signal, pin)));
    if (session?.signal.aborted) return "offline";
    answered ||= replies.some(r => r.value?.complete);
    cache = newest([...replies.flatMap(r => r.value?.events ?? []), ...cache], d, required, pin);
    // Give fallback relays a chance to replace a cold cache before using it.
    if (required && (cache.length || sources === waves.at(-1))) {
      cache = await savedSeeds(session,d,[required],cache);
      if (session.signal.aborted) return "offline";
      cache = newest(cache,d,required,pin);
    }
    try {
      if (required) workerCache.set(cacheKey,cache);
      else sessionStorage.setItem(cacheKey, JSON.stringify(cache));
    } catch {}
    const urls = [...new Set(cache.map(e => e.content))]
      .filter(url => !attempted.has(url)).slice(0, 4);
    if (!urls.length) continue;
    if (required && attempted.size) {
      // Only a newer, authenticated endpoint for this pin can reach here.
      // Its first connection may still be propagating. Do not attribute
      // a previous endpoint's invalid response to this socket.
      session.rejected = false;
      progress.opened = progress.interrupted = progress.unverified = false;
    }
    try {
      return await Promise.any(urls.map(async url => {
        attempted.add(url);
        if (!(await dial(url))) throw Error();
        return pin ? "verified" : new URL(url).host;
      }));
    } catch {
      // Another relay may have a newer signed route for this same pin.
      // An authenticated link rejection, however, applies to every route.
      if (session?.signal.aborted || session?.linkRejected) break;
    }
  }
  return attempted.size ? failure() : answered ? "empty" : "relays";
}

globalThis.veilContactId = contactId;
// The browser's connectivity flag is only a hint after a transport failure.
// Never block local routes or mask a bad signature, ID or configuration.
function networkFailure(reason) {
  return navigator.onLine === false &&
    [undefined,"offline","silent","interrupted","relays"].includes(reason)
    ? "disconnected" : reason;
}

globalThis.checkVeil = async (name, key, manual, pin, fallback) =>
  networkFailure(await connect(name, key, manual, pin, undefined, fallback === true));

let current;
globalThis.openVeilMedia = peer => current?.media?.(peer);
globalThis.dialVeil = (peer,video) => current?.dial?.(peer,video);
globalThis.sendVeil = (target, action, body) => current?.send?.(target, action, body);
globalThis.clearVeilSelection = ticket => current?.clearSelection?.(ticket);
globalThis.findVeil = (id,ticket) => current?.find?.(id,ticket);
globalThis.publishVeil = () => current?.publish?.();
globalThis.refreshVeilPublication = () => current?.refreshPublication?.();
// Ask for a reference attachment's bytes. Resolves to whether the ask was SENT; nothing
// here claims the bytes arrived. The answer travels as the ordinary string notification
// "reference:sent:<request>" / "reference:refused:<request>", which the session already forwards;
// an object notification would be dropped by the page's string-only handling.
const pendingReferences = new Map();
globalThis.fetchVeilReference = async (cid, gid, channelId, epoch) => {
  if(typeof gid !== "string" || !/^[0-9a-f]{64}$/.test(gid)) return false;
  const request = crypto.randomUUID();
  if (!current?.send || typeof cid !== "string" || !/^[0-9a-f]{64}$/.test(cid)) return false;
  const target = globalThis.veilReferenceTarget;
  if (typeof target !== "string" || !/^[0-9a-f]{64}$/.test(target)) return false;
  const answer = new Promise((resolve) => {
    const timer = setTimeout(() => { cleanup(); resolve(false); }, 15000);
    const cleanup = () => {
      clearTimeout(timer);
      pendingReferences.delete(request);
    };
    pendingReferences.set(request, (status) => {
      cleanup();
      resolve(status === "sent");
    });
  });
  current.send(target, "fetchReference", { cid, gid, channelId, epoch, request });
  return answer;
};
globalThis.stopVeil = () => {
  current?.abort();
  current = undefined;
};
globalThis.resumeVeilNetwork = () => current?.resumeNetwork?.();
if (globalThis.document) globalThis.addEventListener("online",globalThis.resumeVeilNetwork);
globalThis.addEventListener("pagehide", () => {
  const notify = current?.onHide;
  globalThis.stopVeil();
  notify?.();
});
globalThis.connectVeil = (name, key, manual, pin, notify, fallback) =>
  globalThis.startVeil(name, key, manual, pin, notify, undefined, undefined, undefined, fallback);
globalThis.startVeil = (name, key, manual, pin, notify, credential, db, groupPin, fallback) => {
  globalThis.stopVeil();
  if (!pin) return notify("badpin");
  const controller = current = new AbortController();
  controller.onHide = () => notify("closed");
  const { signal } = controller;
  let delay = 1000;
  const publication = publicationSession();
  const retries = directRetries();
  const resume = resumeChats();
  if (credential) {
    controller.publish = publication.request;
    controller.refreshPublication = publication.rotate;
  }
  let reconnecting = false;
  let previousRoute;
  let timer;
  // Both the deadline and a network change consume the same retry. Ignore
  // duplicate notifications and callbacks queued for an older connection.
  controller.resumeNetwork = () => {
    if (signal.aborted || timer === undefined) return;
    clearTimeout(timer);
    timer = undefined;
    void attempt();
  };
  signal.addEventListener("abort", () => clearTimeout(timer), {once:true});
  async function attempt() {
    if (signal.aborted) return;
    if (credential?.linked()) {
      let revoked;
      try { revoked = await linkRevocation(db,credential); }
      catch {
        if (!signal.aborted) { globalThis.stopVeil(); notify("storage"); }
        return;
      }
      if (signal.aborted) return;
      if (revoked) { globalThis.stopVeil(); return notify("revoked"); }
    }
    let retrying = false;
    const disconnected = reason => {
      if (signal.aborted || retrying) return;
      retrying = true;
      reconnecting = true;
      if (session.route) previousRoute = session.route;
      publication.disconnect(session);
      controller.find = undefined;
      controller.send = undefined;
      const scheduled = timer = setTimeout(() => {
        if (timer === scheduled) controller.resumeNetwork();
      }, delay);
      reason = networkFailure(reason);
      const detail = ["empty","relays","offline","silent","interrupted","disconnected"].includes(reason) ||
        reason === "unverified";
      notify(detail ? "retrying:"+reason : "retrying");
      delay = Math.min(delay * 2, 60000);
    };
    const session = {
      db, credential, groupPin, signal, disconnected, reconnecting, previousRoute, publication, retries, resume, pending: new Set(), active: false,
      notify: state => notify(state, session.selection),
    };
    let result;
    try {
      result = await connect(name, key, manual, pin, session, fallback === true);
    } catch {
      return disconnected();
    }
    if (signal.aborted || retrying) return;
    // A bad frame during recovery invalidates this socket. Keep the last
    // verified session's retry policy, but never resume on unverified data.
    if (session.linkRejected || (session.rejected && !previousRoute && result !== "verified")) {
      globalThis.stopVeil();
      notify(session.linkRejected ? "delegation" : "rejected");
    } else if (result === "verified") {
      delay = 1000;
      if (credential) {
        publication.connect(session);
        controller.find = session.find;
        controller.clearSelection = session.clearSelection;
        controller.send = session.send;
      }
      notify("online");
      if (!signal.aborted && session.route) {
        const multiple = manual ? fallback === true || manual.includes("\n") : seedPins(pin)?.length > 1;
        if (multiple) notify("seed:" + session.route.pin);
        if (multiple && manual) notify("route:" + new URL(session.route.url).host);
      }
      if (credential) {
        try {
          const {peers,unread} = await recentPeers(db, credential);
          if (!signal.aborted && !retrying && peers.length) {
            notify("peers:"+JSON.stringify(peers));
            for (const id of unread) notify("unread:"+id);
          }
        } catch {
          if (!signal.aborted) { globalThis.stopVeil(); notify("storage"); }
        }
      }
    } else if (result === "invalid" || result === "badpin") {
      globalThis.stopVeil();
      notify(result);
    } else {
      disconnected(result);
    }
  }
  attempt();
};

// No key handles survive this local round-trip check.
//
// Creating an identity mines its proof-of-work, and that is slow here by
// construction: the shipped miner is compiled out for wasm and drives
// std::thread, so this runs in ONE thread inside the profile worker. Measured
// in real Chrome: 64 798 candidates/s against 128 970 native, so the production
// target of 24 bits means ~259 s on average and a p99 near 20 minutes. The
// caller is told this before it starts (powEstimate) and gets progress while it
// runs, instead of a frozen page and a 30 s timeout that would kill it.
globalThis.powEstimate = () => {
  const rate = 64798; // measured, see browser/protocol/src/pow.rs
  return import("./protocol/veil.js").then(async (m) => {
    await m.default();
    const bits = m.pow_target();
    const mean = Math.pow(2, bits) / rate;
    return { bits, meanSeconds: Math.round(mean), p99Seconds: Math.round(-mean * Math.log(0.01)) };
  });
};

globalThis.profileCheck = (create, password, onProgress, hybrid = false) =>
  new Promise((resolve) => {
    const worker = new Worker("./profile-worker.js", { type: "module" });
    // Mining is bounded by the person, not by a wall clock: a short timeout
    // would abort a creation that is merely slow, which is the normal case.
    const timer = create ? null : setTimeout(() => finish("storage"), 30000);
    function finish(result) {
      if (timer) clearTimeout(timer);
      worker.terminate();
      resolve(result);
    }
    worker.onerror = () => finish("storage");
    worker.onmessage = ({ data }) => {
      if (data && typeof data === "object" && data.pow) {
        if (onProgress) onProgress(data);
        return;
      }
      finish(data);
    };
    worker.postMessage({ create, password, hybrid });
  });

// Authenticated sessions are owned by one dedicated worker. Stop it on
// replacement, manual logout, pagehide or expiration of its delegation.
globalThis.loginVeil = (address, pin, password, notify, name, key, onIdentity, fallback) => {
  globalThis.stopVeil();
  if (address) {
    const {routes,error}=manualRoutes(address,pin);
    if (error==="invalid") return notify("address");
    if (error || !routes[0].pin) return notify("badpin");
  } else if (!seedPins(pin)?.length) return notify("badpin");
  if (!address && !name) return notify("address");
  const controller = current = new AbortController();
  controller.onHide = () => notify("closed");
  const worker = new Worker("./profile-worker.js", {type:"module"});
  let selected, selection=0, online = false;
  controller.publish = () => worker.postMessage("publish");
  controller.send = (target, action, body) => worker.postMessage({target,action,body});
  const media=library((action,body)=>controller.send(selected,action,body));
  const cloudPlayer=library((action,body)=>controller.send("cloud",action,body),true);
  controller.media=peer=>{
    if(online && peer==="cloud") return cloudPlayer.open();
    if(online && selected===peer) media.open();
  };
  const calls = webCalls((peer, signal) => {
    if (peer === selected && online) controller.send(peer,"rtc",JSON.stringify(signal));
  });
  let archiveReader;
  globalThis.readVeilHistory = async (owner, peer, password) => {
    if (!online || selected !== peer || controller.signal.aborted || archiveReader) return "cancel";
    archiveReader = new AbortController();
    try {
      return await readArchive(owner, peer, password, archiveReader.signal);
    } finally {
      archiveReader = undefined;
    }
  };
  function resetPresentation(leaving=false){
    archiveReader?.abort();
    media.close();
    cloudPlayer.close();
    if(leaving) calls.leave();
    else calls.reset();
  }
  controller.dial = (peer,video) => {
    if (online && peer === selected) calls.dial(peer,video);
  };
  controller.clearSelection = () => {
    resetPresentation(true);
    selected = globalThis.veilReferenceTarget = undefined;
    worker.postMessage({clearSelection:true,selection:++selection});
  };
  controller.find = id => {
    if (!online) return;
    resetPresentation(true);
    selected = /^[a-f0-9]{64}$/i.test(id) ? id : undefined;
    // The reference-ask helper needs the selected conversation id; it runs in the
    // worker, where `selected` is not in scope.
    globalThis.veilReferenceTarget = selected;
    worker.postMessage({find:id,selection:++selection});
  };
  const deadline = setTimeout(() => finish("storage"), 30000);
  controller.signal.addEventListener("abort", () => {
    resetPresentation();
    clearTimeout(deadline);
    worker.terminate();
    delete globalThis.readVeilHistory;
  }, {once:true});
  function finish(state) {
    if (controller.signal.aborted) return;
    globalThis.stopVeil();
    notify(state);
  }
  worker.onerror = () => finish("storage");
  worker.onmessage = ({data}) => {
    if (controller.signal.aborted) return;
    clearTimeout(deadline);
    if (data?.connecting === true) {
      // Only after unlock: the worker initially accepts profile operations.
      controller.resumeNetwork = () => worker.postMessage("network-restored");
      return;
    }
    if (data?.dialogEvent) {
      if (!online || data.selection!==selection) return;
      data=data.dialogEvent;
    }
    if (data?.media) {
      if(online && data.target==="cloud") cloudPlayer.receive(data.media);
      else if(online && data.target===selected) media.receive(data.media);
      return;
    }
    if (data?.rtc) {
      if (online && data.peer === selected) calls.receive(data.peer,data.rtc);
      return;
    }
    const retry = data === "retrying" || (typeof data === "string" && data.startsWith("retrying:"));
    if (retry || ["lookup:expired","lookup:changed","chat:failed"].includes(data)) resetPresentation();
    if (data?.mirrorFile) {
      if (online) {
        globalThis.saveVeilFile(data.mirrorFile.name,data.mirrorFile.bytes);
        notify("mirror-file:done");
      }
      return;
    }
    if (data?.file) {
      if (data.target===selected && online) globalThis.saveVeilFile(data.file.name,data.file.bytes);
      return;
    }
    if (data?.invite) {
      if (!data.id || contactId(data.invite) !== data.id) return finish("invalid");
      return onIdentity?.(data.id, data.invite, data.linked);
    }
    if (data === "cloud-write:locked") cloudPlayer.close();
    if (online && /^seed:[a-f0-9]{64}$/.test(data)) return notify(data);
    if (online && typeof data==="string" && data.startsWith("route:")) return notify(data);
    if (retry) online = false;
    if (data === "online") {
      online = true;
      if (selected) worker.postMessage({find:selected,selection:++selection});
    }
    if (data.startsWith("cloud-note:") || data.startsWith("cloud-write:") || data.startsWith("cloud:") || data.startsWith("mirror-queue:") || data.startsWith("mirror-file:") || data.startsWith("mirrors:") || data.startsWith("unread:") || data.startsWith("pending:") || data.startsWith("peers:") || data.startsWith("chat:") || data.startsWith("lookup:") || data.startsWith("reference:") || retry || ["online","published","unconfirmed"].includes(data)) {
      // The reference answer is consumed by the ask helper, not shown as a state.
      if(data.startsWith("reference:")) {
        const [,status,request] = data.split(":");
        pendingReferences.get(request)?.(status);
      }
      if (!data.startsWith("reference:")) notify(data);
    }
    else finish(data);
  };
  worker.postMessage({password, login:{address,pin,name,key,fallback:fallback === true}});
};

import { linkGrant } from "./invite.js";
let pairing;
import { scanPairCode, stopPairCamera } from "./pair-camera.js";
globalThis.scanVeilPairing = reply => {
  if (reply && !pairing) return Promise.resolve("expired");
  return scanPairCode(reply ? pairing.expected : null);
};
globalThis.cancelVeilPairing = () => {
  stopPairCamera();
  pairing?.close();
};
globalThis.beginVeilPairing = (source, onExpired) => {
  globalThis.cancelVeilPairing();
  const expected = contactId(source);
  if (!expected) return Promise.resolve("invalid");
  const worker = new Worker("./profile-worker.js", {type:"module"});
  const deadline = performance.now() + 1800000;
  let resolvePending;
  const close = () => {
    clearTimeout(timer);
    worker.terminate();
    if (pairing?.worker === worker) {
      stopPairCamera();
      pairing = undefined;
    }
    resolvePending?.("expired");
  };
  const timer = setTimeout(() => {
    close();
    onExpired?.();
  },1800000);
  function run(data) {
    return new Promise(resolve => {
      if(resolvePending) return resolve("busy");
      resolvePending=resolve;
      worker.postMessage(data);
    });
  }
  pairing = {worker, close, expected, deadline, run};
  worker.onmessage = ({data}) => {
    const resolve=resolvePending;
    resolvePending=undefined;
    if (!data.startsWith("veil:device?") && data !== "invalid") close();
    resolve?.(data);
  };
  worker.onerror = close;
  return run({prepare:true});
};
globalThis.finishVeilPairing = (token,password) => {
  if (!pairing || performance.now() >= pairing.deadline) return Promise.resolve("expired");
  const {expected,run} = pairing;
  const grant = linkGrant(token.trim(),expected);
  if (!grant) return Promise.resolve("invalid");
  return run({pair:{expected,...grant},password});
};
