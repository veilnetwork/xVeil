// One encrypted checkpoint per chat. Compare the previous ciphertext
// within the same read/write transaction, so two open tabs cannot both send
// using the same persisted chain position.
// A new chat uses the peer identity, independent of registry order. For an
// old chat retain its original AAD and encrypted files without copying them.
// The encrypted pointer remains usable after a device leaves the registry.
async function selectArchive(db, probe, now, credential) {
  const zero = "0".repeat(64);
  probe.use_archive_anchor(zero);
  const stable = probe.history_slot(now());
  const pointer = "anchor." + stable;
  const candidates = new Map();
  for (const id of new Set(probe.legacy_devices().split(",").filter(Boolean))) {
    probe.use_archive_anchor(id);
    candidates.set(probe.history_slot(now()), id);
  }
  probe.use_archive_anchor(zero);
  candidates.delete(stable);
  const anchor = await new Promise((resolve, reject) => {
    const tx = db.transaction("vault", "readwrite");
    const store = tx.objectStore("vault");
    const saved = store.get(pointer);
    const current = store.getKey("chat." + stable);
    let chosen = zero;
    current.onsuccess = () => {
      if (saved.result !== undefined) {
        if (!(saved.result instanceof Uint8Array) || current.result !== undefined)
          return tx.abort();
        chosen = credential.open_peer(saved.result, pointer);
        if (!chosen) return tx.abort();
      } else if (current.result === undefined) {
        for (const [hash, id] of candidates) {
          const req = store.getKey("chat." + hash);
          req.onsuccess = () => {
            if (req.result === undefined) return;
            if (chosen !== zero) return tx.abort();
            chosen = id;
            const bytes = credential.seal_peer(id, pointer);
            if (!bytes) return tx.abort();
            store.add(bytes, pointer);
          };
        }
      }
    };
    tx.oncomplete = () => resolve(chosen);
    tx.onabort = () => reject(Error("archive"));
  });
  probe.use_archive_anchor(anchor);
  return anchor !== zero;
}

export async function journal(db, probe, now, credential, peer, deviceGroup = false) {
  const legacy = await selectArchive(db, probe, now, credential);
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
  if (legacy && record === undefined) throw Error("missing archive");
  const fileSlot = id => "file."+slot.slice(5)+"."+id;
  let current = record;
  const files = new Map();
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
    stageFile(id, data) {
      files.set(id,data ? probe.file_record(id,data,true,now()) : null);
    },
    async readFile(id) {
      const sealed = await new Promise((resolve,reject)=>{
        const req=db.transaction("vault").objectStore("vault").get(fileSlot(id));
        req.onsuccess=()=>resolve(req.result);
        req.onerror=()=>reject(Error("read file"));
      });
      if (!(sealed instanceof Uint8Array) || sealed.length>16777256 ||
          "chat."+probe.history_slot(now())!==slot) return;
      return probe.file_record(id,sealed,false,now());
    },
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
      await commitAll(db, [this.prepare(state, unread)]);
    },
    prepare(state, unread = false) {
      if ("chat." + probe.history_slot(now()) !== slot)
        throw Error("conversation changed");
      const marker =
        !deviceGroup && (unread || current === undefined) ? entry(unread) : undefined;
      const sealed = probe.checkpoint(state, now());
      return {
        stage(store) {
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
              return store.transaction.abort();
            for (const [id,bytes] of files) {
              if (bytes) store.put(bytes,fileSlot(id));
              else store.delete(fileSlot(id));
            }
            store.put(sealed, slot);
            if (marker) store.put(marker, index);
          };
        },
        finish() {
          files.clear();
          current = sealed;
        },
      };
    },
  };
}

// A group send advances several independent ratchets. Commit every
// participant's checkpoint and the new author chain before sending any bytes.
export async function commitAll(db, changes) {
  await new Promise((resolve, reject) => {
    const tx = db.transaction("vault", "readwrite", {durability: "strict"});
    tx.oncomplete = () => resolve();
    tx.onabort = () => reject(Error("write"));
    try {
      const store = tx.objectStore("vault");
      for (const change of changes) change.stage(store);
    } catch {
      tx.abort();
    }
  });
  for (const change of changes) change.finish();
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

// Checks come exclusively from authenticated documents in Probe. Use one
// transaction so a second tab cannot interleave a stale read with the writes.
// Presence alone blocks a device. No plain peer IDs or key IDs are stored.
export function checkRecipientsAgainstVault(db, credential, checks) {
  const retired = new Set(), active = new Map();
  for (const row of checks.split(";")) {
    const [peer, current, withdrawn] = row.split(":");
    const slot = device => {
      const key = credential.retired_slot(peer,device);
      if (!key) throw Error("recipient index");
      return "withdrawn."+key;
    };
    for (const device of withdrawn.split(",").filter(Boolean)) retired.add(slot(device));
    for (const device of current.split(",").filter(Boolean)) active.set(slot(device),peer);
  }
  return new Promise((resolve,reject)=>{
    const blocked = new Set();
    const tx = db.transaction("vault",retired.size ? "readwrite" : "readonly");
    const store = tx.objectStore("vault");
    tx.onabort = () => reject(Error("recipient index"));
    tx.oncomplete = () => resolve(blocked);
    for (const key of retired) store.put(1,key);
    for (const [key,peer] of active) {
      const read = store.getKey(key);
      read.onsuccess = () => { if (read.result !== undefined) blocked.add(peer); };
    }
  });
}

// The signed issue time only rejects older documents. It never authorizes a
// device or acts as a clock. Serialize across tabs and bind to the device key.
export function acceptLinkIssue(db, credential, issue) {
  if (typeof issue !== "bigint" || issue < 0n || issue > 0xffffffffffffffffn)
    throw Error("link issue");
  const slot = "link-issue.v1";
  // Use the existing authenticated 32-byte vault record with distinct AAD.
  const value = issue.toString(16).padStart(64,"0");
  return new Promise((resolve,reject) => {
    const tx = db.transaction("vault","readwrite");
    const store = tx.objectStore("vault");
    const read = store.get(slot);
    let allowed = false;
    tx.onabort = () => reject(Error("link issue"));
    tx.oncomplete = () => resolve(allowed);
    read.onsuccess = () => {
      try {
        if (read.result !== undefined) {
          if (!(read.result instanceof Uint8Array)) return tx.abort();
          const saved = credential.open_peer(read.result,slot);
          if (!/^0{48}[0-9a-f]{16}$/.test(saved)) return tx.abort();
          if (saved > value) return;
          if (saved === value) { allowed = true; return; }
        }
        const sealed = credential.seal_peer(value,slot);
        if (!sealed) return tx.abort();
        store.put(sealed,slot);
        allowed = true;
      } catch { tx.abort(); }
    };
  });
}
