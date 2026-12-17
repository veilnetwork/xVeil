import init, { Pairing, Miner, create_profile, create_profile_for_seed, pow_target, unlock_profile } from "./protocol/veil.js";

// Creating an identity mines proof-of-work over its master key first, in ONE
// thread and in bounded chunks: the shipped miner is compiled out for wasm and
// drives std::thread. Measured in real Chrome, 64 798 candidates/s, so the
// production target of 24 bits averages ~259 s. The person is warned before this
// starts (powEstimate) and sees progress while it runs; the seed is generated
// here and only the sealed record leaves this function.
async function createMined(password) {
  const seed = crypto.getRandomValues(new Uint8Array(32));
  const miner = Miner.for_seed(seed, pow_target());
  const started = performance.now();
  try {
    while (!miner.found()) {
      miner.step(20000);
      postMessage({
        pow: true,
        tried: miner.tried(),
        bestBits: miner.best_bits(),
        target: miner.target(),
        seconds: Math.round((performance.now() - started) / 1000),
      });
      // Yield so the worker stays responsive and the page keeps painting.
      await new Promise((r) => setTimeout(r, 0));
    }
    const nonce = miner.nonce();
    const record = create_profile_for_seed(password, seed, nonce);
    if (!(record instanceof Uint8Array)) throw Error("seal");
    return record;
  } finally {
    miner.free();
    seed.fill(0);
  }
}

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

let pairing;
self.onmessage = async ({ data: { create, password, login, prepare, pair } }) => {
  let db, profile;
  try {
    await init();
    db = await database();
    const old = await access(db);
    if (pair || prepare) {
      if (old !== undefined) return postMessage("exists");
      if (prepare) {
        pairing = new Pairing();
        const pk = btoa(String.fromCharCode(...pairing.public_key()));
        return postMessage("veil:device?pk="+pk+"&a=ed25519&nc=");
      }
      const record = pairing?.complete(password,pair.expected,pair.document,BigInt(Math.floor(Date.now()/1000)));
      if (!record) return postMessage("invalid");
      pairing.free();
      pairing = undefined;
      await access(db,record);
      return postMessage("linked");
    }
    if (create && old !== undefined) return postMessage("exists");
    if (!create && old === undefined) return postMessage("missing");
    const record = create ? await createMined(password) : old;
    if (!(record instanceof Uint8Array) || record.length > 16476)
      return postMessage("invalid:record");
    profile = unlock_profile(password, record);
    if (!profile) return postMessage("invalid:unlock");
    const id = Array.from(profile.id(), (b) =>
      b.toString(16).padStart(2, "0"),
    ).join("");
    if (create) await access(db, record);
    if (!login) return postMessage(id);
    let credential;
    try {
      credential = profile.delegate(BigInt(Math.floor(Date.now() / 1000)));
    } catch { return postMessage("delegation"); }
    profile.free();
    profile = null;
    // Keep native group policy independent of Flutter rendering and FFI.
    // On browsers without WasmGC, ordinary encrypted chats still work.
    try {
      const policy = await import("./protocol/space.mjs");
      const app = await policy.compileStreaming(fetch("./protocol/space.wasm"));
      (await app.instantiate({})).invokeMain();
    } catch { /* No signed channel preview without native policy. */ }
    await import("./discovery.js");
    const sessionMs = Math.min(3600000, Number(credential.expires())*1000 - Date.now());
    const until = performance.now() + sessionMs;
    function expire() {
      globalThis.stopVeil();
      credential.free();
      postMessage("expired");
      self.close();
    }
    setTimeout(expire, sessionMs);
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
        const algo = {0:"ed25519",3:"ed25519+falcon512",4:"ed25519+falcon1024"}[credential.master_algo()];
        postMessage({id, linked:credential.linked(), invite: "veil:bootstrap?pk=" + pk + "&a="+algo+"&nc="});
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
