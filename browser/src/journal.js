// One encrypted checkpoint per device pair. Compare the previous ciphertext
// within the same read/write transaction, so two open tabs cannot both send
// using the same persisted chain position.
export async function journal(db, probe, now, credential, peer) {
  const slot = "chat."+probe.history_slot(now());
  const index = "peer."+slot.slice(5);
  const entry = credential.seal_peer(peer,index);
  if (!entry) throw Error("peer");
  const previous = await new Promise((resolve,reject)=>{
    const tx = db.transaction("vault","readonly");
    const get = tx.objectStore("vault").get(slot);
    tx.oncomplete = ()=>resolve(get.result);
    tx.onabort = ()=>reject(Error("read"));
  });
  let current = previous;
  if (current !== undefined && (!(current instanceof Uint8Array) || current.length > 8388608))
    throw Error("record");
  return {
    saved: current === undefined ? {} : JSON.parse(probe.resume_history(current,now())),
    async commit(state) {
      const sealed = probe.checkpoint(state,now());
      await new Promise((resolve,reject)=>{
        const tx = db.transaction("vault","readwrite",{durability:"strict"});
        const store = tx.objectStore("vault");
        const get = store.get(slot);
        get.onsuccess = () => {
          const old = get.result;
          if (current === undefined ? old !== undefined :
              !(old instanceof Uint8Array) || old.length !== current.length ||
              !old.every((b,i)=>b===current[i])) return tx.abort();
          store.put(sealed,slot);
          if (current === undefined) store.put(entry,index);
        };
        tx.oncomplete = ()=>resolve();
        tx.onabort = ()=>reject(Error("write"));
      });
      current = sealed;
    },
  };
}

export function recentPeers(db, credential) {
  return new Promise((resolve,reject)=>{
    const tx = db.transaction("vault","readonly");
    const peers = new Set();
    const req = tx.objectStore("vault").openCursor(IDBKeyRange.bound("peer.","peer/"),"prev");
    req.onsuccess = ()=>{
      const cursor = req.result;
      if (!cursor || peers.size >= 100) return;
      const record = cursor.value;
      if (record instanceof Uint8Array && record.length === 72) {
        const peer = credential.open_peer(record,cursor.key);
        if (peer) peers.add(peer);
      }
      cursor.continue();
    };
    tx.oncomplete = ()=>resolve([...peers]);
    tx.onabort = ()=>reject(Error("read"));
  });
}
