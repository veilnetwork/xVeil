import { bytesToHex, hexToBytes } from "@noble/hashes/utils.js";
import { content } from "./content.js";
import { groupPullScope, requestGroupContent } from "./group-content.js";

// One explicit pull per linked browser. The history author, not the peer
// named inside the mirror, is the device allowed to return these bytes.
export function deviceFiles(view, gid, local, pk, sign, write, notify) {
  const scope = groupPullScope();
  let pending;
  function allowed(cid) {
    return pending && pending.cid === cid &&
      scope.allowed(pending.source,cid,performance.now()) &&
      view.messages(pending.peer).some(m=>m.cid===cid && m.source===pending.source);
  }
  function finish(result) {
    if (!pending) return;
    scope.close(pending.source,pending.cid);
    pending = undefined;
    notify(result);
  }
  const transfer = content([],null,frame=>allowed(pending?.cid) &&
    write(hexToBytes(pending.source),frame),null,()=>{},finish,()=>false,{
      allowed,
      complete(m,bytes) {
        if (allowed(m.id)) finish({...pending,mirrorFile:{name:m.name,bytes}});
      },
    });
  return {
    active:()=>!!pending,
    request(peer,cid) {
      if (pending || transfer.active() || typeof cid!=="string") return false;
      const source=view.messages(peer).find(m=>m.cid===cid)?.source;
      if (!source) return false;
      const nonce=bytesToHex(crypto.getRandomValues(new Uint8Array(12)));
      const tsMs=BigInt(Date.now());
      const sent=requestGroupContent({
        gid,cid,requester:local,nonce,tsMs,pubKey:pk,
        canonical:()=>sign(gid,cid,nonce,tsMs),sign:sig=>sig,
        holder:source,scope,write:frame=>write(hexToBytes(source),frame),
        now:performance.now(),
      });
      if (sent) pending={peer,cid,source,until:performance.now()+20000};
      return sent;
    },
    receive(packet) {
      if (!pending || bytesToHex(packet.subarray(0,32))!==pending.source) return;
      let frame;
      try { frame=JSON.parse(new TextDecoder().decode(packet.subarray(32))); }
      catch { return; }
      if (frame?.t===40 || frame?.t===16) transfer.receive(frame);
    },
    async pump() {
      if (pending && (!allowed(pending.cid) ||
          (!transfer.active() && performance.now()>pending.until))) finish("chat:failed");
      await transfer.pump();
    },
  };
}
