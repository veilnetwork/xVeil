// One encrypted checkpoint per device pair. Compare the previous ciphertext
// within the same read/write transaction, so two open tabs cannot both send
// using the same persisted chain position.
export async function journal(db, probe, now, credential, peer) {
  const slot = "chat." + probe.history_slot(now());
  const index = "peer." + slot.slice(5);
  // Use two AAD domains for the same fixed-size peer record. Legacy
  // entries remain readable and mark the conversation as already seen.
  const unreadDomain = "unread." + index;
  function entry(unread) {
    const bytes = credential.seal_peer(peer, unread ? unreadDomain : index);
    if (!bytes) throw Error("peer");
    return bytes;
  }
  const { record, marker: previousMarker } = await new Promise(
    (resolve, reject) => {
      const tx = db.transaction("vault", "readonly");
      const store = tx.objectStore("vault");
      const get = store.get(slot);
      const marker = store.get(index);
      tx.oncomplete = () =>
        resolve({ record: get.result, marker: marker.result });
      tx.onabort = () => reject(Error("read"));
    },
  );
  let current = record;
  if (
    current !== undefined &&
    (!(current instanceof Uint8Array) || current.length > 8388608)
  )
    throw Error("record");
  return {
    saved:
      current === undefined
        ? {}
        : JSON.parse(probe.resume_history(current, now())),
    async markRead() {
      if (
        !current ||
        !(previousMarker instanceof Uint8Array) ||
        previousMarker.length !== 72 ||
        credential.open_peer(previousMarker, unreadDomain) !== peer
      )
        return;
      const read = entry(false);
      await new Promise((resolve, reject) => {
        const tx = db.transaction("vault", "readwrite");
        const store = tx.objectStore("vault");
        const get = store.get(index);
        // An older tab must never clear a more recent unread marker.
        get.onsuccess = () => {
          const marker = get.result;
          if (
            marker instanceof Uint8Array &&
            marker.length === 72 &&
            marker.every((b, i) => previousMarker[i] === b)
          )
            store.put(read, index);
        };
        tx.oncomplete = () => resolve();
        tx.onabort = () => reject(Error("read marker"));
      });
    },
    async commit(state, unread = false) {
      if ("chat." + probe.history_slot(now()) !== slot)
        throw Error("conversation changed");
      const marker =
        unread || current === undefined ? entry(unread) : undefined;
      const sealed = probe.checkpoint(state, now());
      await new Promise((resolve, reject) => {
        const tx = db.transaction("vault", "readwrite", {
          durability: "strict",
        });
        const store = tx.objectStore("vault");
        const get = store.get(slot);
        get.onsuccess = () => {
          const old = get.result;
          if (
            current === undefined
              ? old !== undefined
              : !(old instanceof Uint8Array) ||
                old.length !== current.length ||
                !old.every((b, i) => b === current[i])
          )
            return tx.abort();
          store.put(sealed, slot);
          if (marker) store.put(marker, index);
        };
        tx.oncomplete = () => resolve();
        tx.onabort = () => reject(Error("write"));
      });
      current = sealed;
    },
  };
}

export function recentPeers(db, credential) {
  return new Promise((resolve, reject) => {
    const tx = db.transaction("vault", "readonly");
    const peers = new Set(),
      unread = new Set();
    const req = tx
      .objectStore("vault")
      .openCursor(IDBKeyRange.bound("peer.", "peer/"), "prev");
    req.onsuccess = () => {
      const cursor = req.result;
      if (!cursor || peers.size >= 100) return;
      const record = cursor.value;
      if (record instanceof Uint8Array && record.length === 72) {
        const fresh = credential.open_peer(record, "unread." + cursor.key);
        const peer = fresh || credential.open_peer(record, cursor.key);
        if (fresh) unread.add(fresh);
        if (peer) peers.add(peer);
      }
      cursor.continue();
    };
    tx.oncomplete = () => resolve({ peers: [...peers], unread });
    tx.onabort = () => reject(Error("read"));
  });
}
