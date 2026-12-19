import { bytesToHex, hexToBytes } from "@noble/hashes/utils.js";
import { blake3 } from "@noble/hashes/blake3.js";
import { ed25519 } from "@noble/curves/ed25519.js";
import { content, manifest } from "./content.js";
import { groupPullScope, requestGroupContent } from "./group-content.js";

// One explicit pull per linked browser. The history author, not the peer
// named inside the mirror, is the device allowed to return these bytes.
export function deviceFiles(view, gid, local, pk, sign, write, notify, holder) {
  const scope = groupPullScope();
  let pending, ask, offer, expiry;
  let closed=false;
  const recent=new Set();
  function authorized(request) {
    return !closed && request && performance.now()<request.until &&
      view.canServe(request.sender) && holder.active(request.key) &&
      (!request.cloud || !!view.localFile(request.cid));
  }
  function consider(sender,frame) {
    if (!holder || ask || offer?.transfer.active() || !view.canServe(sender)) return;
    try {
      const r=JSON.parse(frame.b);
      const {cid,req,n,ts}=r;
      if (r.gid!==gid || (req!==holder.owner && req!==sender) ||
          Object.keys(r).length!==7 || typeof cid!=="string" || !/^[a-f0-9]{64}$/.test(cid) ||
          typeof n!=="string" || !/^[a-f0-9]{24}$/.test(n) || recent.has(n) ||
          !Number.isSafeInteger(ts) || Math.abs(Date.now()-ts)>600000) return;
      const decode=s=>Uint8Array.from(atob(s),c=>c.charCodeAt(0));
      const key=decode(r.apk);
      const data=new TextEncoder().encode(JSON.stringify({gid,cid,req,n,ts}));
      if (key.length!==32 || bytesToHex(blake3(key))!==sender ||
          !ed25519.verify(decode(r.sig),data,key,{zip215:false})) return;
      const request={sender,key,cid,until:performance.now()+600000};
      if (!authorized(request)) return;
      recent.add(n);
      if (recent.size>256) recent.delete(recent.values().next().value);
      ask=request;
    } catch { return; }
  }
  async function serve(request) {
    if (!authorized(request)) return;
    const {sender,cid}=request;
    const file=await holder.readMirroredFile(sender,cid);
    if (!file || !authorized(request)) return;
    request.cloud=file.cloud;
    const m=manifest(file.name,file.bytes,file.mid,file.mts,file.ps);
    if (m?.id!==cid) return;
    const send=frame=>authorized(request) && write(hexToBytes(sender),frame);
    // Holder hints are eventless. A sibling must never create a new chat offer.
    const {mid,mts,...hint}=m;
    if (!send({t:40,v:2,b:JSON.stringify({...hint,datagramsOnly:true})})) return;
    const transfer=content([{mine:true,slot:cid,manifest:m}],
      {readFile:async()=>file.bytes},send);
    offer={...request,transfer};
    clearTimeout(expiry);
    expiry=setTimeout(()=>{offer=undefined;},600000);
    expiry.unref?.();
  }
  function pull(source,cid) {
    const nonce=bytesToHex(crypto.getRandomValues(new Uint8Array(12)));
    const tsMs=BigInt(Date.now());
    return requestGroupContent({
      gid,cid,requester:local,nonce,tsMs,pubKey:pk,
      canonical:()=>sign(gid,cid,nonce,tsMs),sign:sig=>sig,
      holder:source,scope,write:frame=>write(hexToBytes(source),frame),
      now:performance.now(),
    });
  }
  function allowed(cid) {
    return pending && pending.cid === cid &&
      scope.allowed(pending.source,cid,performance.now()) &&
      view.messages(pending.peer).some(m=>m.cid===cid && m.source===pending.source);
  }
  function finish(result) {
    if (!pending) return;
    scope.close(pending.source,pending.cid);
    const done=pending.done ?? notify;
    pending = undefined;
    done(result);
  }
  const transfer = content([],null,frame=>allowed(pending?.cid) &&
    write(hexToBytes(pending.source),frame),null,()=>{},finish,()=>false,{
      allowed,
      complete(m,bytes) {
        if (allowed(m.id)) finish({...pending,ps:m.ps,mirrorFile:{name:m.name,bytes}});
      },
    });
  return {
    close() {
      closed=true;
      clearTimeout(expiry);
      pending=ask=offer=undefined;
      recent.clear();
    },
    active:()=>!!pending || !!ask || !!offer?.transfer.active(),
    cancelPreview(request) {
      // Only a player request can be cancelled by closing the viewer.
      // An export or an undo copy uses the same transport but has no ticket.
      if (!request || pending?.preview!==request) return;
      scope.close(pending.source,pending.cid);
      transfer.cancelScoped();
      pending=undefined;
    },
    request(peer,cid,done,preview) {
      if (closed || pending || transfer.active() || typeof cid!=="string") return false;
      const source=view.messages(peer).find(m=>m.cid===cid)?.source;
      if (!source) return false;
      if (!pull(source,cid)) return false;
      const start=performance.now();
      pending={peer,cid,source,done,preview,until:start+20000,retries:[start+4000,start+10000]};
      return true;
    },
    receive(packet) {
      if (closed) return;
      const sender=bytesToHex(packet.subarray(0,32));
      let frame;
      try { frame=JSON.parse(new TextDecoder().decode(packet.subarray(32))); }
      catch { return; }
      if (frame?.v!==2) return;
      if (frame.t===26) return consider(sender,frame);
      if (frame.t===15 && sender===offer?.sender && authorized(offer))
        return offer.transfer.receive(frame);
      if (sender!==pending?.source) return;
      if (frame?.t===40 || frame?.t===16) transfer.receive(frame);
    },
    async pump() {
      if (closed) return;
      if (pending && (!allowed(pending.cid) ||
          (!transfer.active() && performance.now()>pending.until))) finish("chat:failed");
      // Until the manifest arrives the piece transport has nothing to retry.
      // Keep the original deadline and holder, but sign a fresh nonce each time.
      if (pending && !transfer.active() && performance.now()>=pending.retries[0]) {
        pending.retries.shift();
        if (!pull(pending.source,pending.cid)) finish("chat:failed");
      }
      if (ask) {
        const request=ask;
        ask=undefined;
        await serve(request);
      }
      if (offer && !authorized(offer)) {
        clearTimeout(expiry);
        offer=undefined;
      }
      if (offer) await offer.transfer.pump();
      await transfer.pump();
    },
  };
}
