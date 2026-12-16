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

self.onmessage = async ({ data: { create, password, login } }) => {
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
    if (!login) return postMessage(id);
    const credential = profile.delegate(BigInt(Math.floor(Date.now() / 1000)));
    profile.free();
    profile = null;
    await import("./discovery.js");
    const until = performance.now() + 3600000;
    function expire() {
      globalThis.stopVeil();
      credential.free();
      postMessage("expired");
      self.close();
    }
    setTimeout(expire, 3600000);
    self.onmessage = ({ data }) => {
      if (performance.now() >= until) return expire();
      if (typeof data?.target === "string") globalThis.sendVeil(data.target, data.action, data.body);
      if (typeof data?.find === "string") globalThis.findVeil(data.find);
      if (data === "clearSelection") globalThis.clearVeilSelection();
      if (data === "publish") globalThis.publishVeil();
    };
    globalThis.startVeil(login.name, login.key, login.address, login.pin, state => {
      if (performance.now() >= until) return expire();
      if (state === "online") {
        const pk = btoa(String.fromCharCode(...credential.contact_public_key()));
        postMessage({id, invite: "veil:bootstrap?pk=" + pk + "&a=ed25519&nc="});
      }
      postMessage(state === "invalid" ? "address" : state);
    }, credential, db);
    db = null; // Held by the session until worker termination.
  } catch {
    postMessage("storage");
  } finally {
    profile?.free();
    db?.close();
  }
};
