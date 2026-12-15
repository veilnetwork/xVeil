import init, { create_profile, unlock_profile } from "./protocol/veil.js";

function database() {
  return new Promise((resolve, reject) => {
    const req = indexedDB.open("xveil-browser-test-v1", 1);
    req.onupgradeneeded = () => req.result.createObjectStore("vault");
    req.onerror = req.onblocked = () => reject(Error("storage"));
    req.onsuccess = () => resolve(req.result);
  });
}

function access(db, record) {
  return new Promise((resolve, reject) => {
    const tx = db.transaction("vault", record ? "readwrite" : "readonly");
    const store = tx.objectStore("vault");
    const req = record ? store.add(record, "identity") : store.get("identity");
    tx.oncomplete = () => resolve(req.result);
    tx.onabort = () => reject(Error("storage"));
  });
}

self.onmessage = async ({ data: { create, password } }) => {
  let db, profile;
  try {
    await init();
    db = await database();
    const old = await access(db);
    if (create && old !== undefined) return postMessage("exists");
    if (!create && old === undefined) return postMessage("missing");
    const record = create ? create_profile(password) : old;
    if (!(record instanceof Uint8Array) || record.length !== 92)
      return postMessage("invalid");
    profile = unlock_profile(password, record);
    if (!profile) return postMessage("invalid");
    const id = Array.from(profile.id(), (b) =>
      b.toString(16).padStart(2, "0"),
    ).join("");
    if (create) await access(db, record);
    postMessage(id);
  } catch {
    postMessage("storage");
  } finally {
    profile?.free();
    db?.close();
  }
};
