import init, { verify_device_authority, Pairing, Miner, MonotonicClock, advance_checkpoint, checkpoint_epoch, create_hybrid_profile_for_seed, create_profile_for_seed, pow_target, seal_checkpoint, unlock_profile } from "./protocol/veil.js";

// Creating an identity mines proof-of-work over its master key first, in ONE
// thread and in bounded chunks: the shipped miner is compiled out for wasm and
// drives std::thread. Measured in real Chrome, 64 798 candidates/s, so the
// production target of 24 bits averages ~259 s. The person is warned before this
// starts (powEstimate) and sees progress while it runs; the seed is generated
// here and only the sealed record leaves this function.
async function createMined(password, hybrid) {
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
    const record = (hybrid ? create_hybrid_profile_for_seed : create_profile_for_seed)(password, seed, nonce);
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

const EPOCH_PERIOD = 8 * 24 * 3600;
const EPOCH_OVERLAP = 7 * 24 * 3600 + 7 * 3600;

// Serialize read and update across tabs. A stale worker must never roll back
// another worker's rotation or overwrite an unreadable checkpoint.
function checkpoint(db, key, previous, next) {
  return new Promise((resolve, reject) => {
    const tx = db.transaction("vault", "readwrite");
    const store = tx.objectStore("vault");
    const req = store.get("epoch");
    let result;
    req.onsuccess = () => {
      try {
        const stored = req.result;
        if (previous && (!(stored instanceof Uint8Array) ||
            stored.length !== previous.length || !previous.every((v,i) => stored[i] === v))) {
          throw Error("stale");
        }
        const sealed = next ?? stored ?? seal_checkpoint(0n, 0n, BigInt(EPOCH_PERIOD), key);
        if (!(sealed instanceof Uint8Array) || stored === null) throw Error("checkpoint");
        result = { sealed, epoch: checkpoint_epoch(sealed, key) };
        if (next || stored === undefined) store.put(sealed, "epoch");
      } catch {
        result = { refused: true };
      }
    };
    tx.oncomplete = () => resolve(result);
    tx.onabort = () => reject(Error("storage"));
  });
}

// Accrue observed monotonic time into the checkpoint and rotate when the epoch
// moves. Elapsed only counts while this page runs, so rotation is slower than the
// wall period, never faster - the native rule already advances only on observed
// elapsed time.
async function accrue(db, key, state, clock, credential, active) {
  if (state.refused) return state;
  const observed = clock.elapsed_secs();
  if (observed === 0) return state;
  let sealed;
  try {
    sealed = advance_checkpoint(state.sealed, BigInt(observed), BigInt(EPOCH_PERIOD), key);
  } catch {
    return { ...state, refused: true };
  }
  const epoch = checkpoint_epoch(sealed, key);
  const saved = await checkpoint(db, key, state.sealed, sealed);
  // Checkpoint I/O can finish after the session released its WASM handles.
  if (!active()) return null;
  if (saved.refused) return saved;
  if (epoch > state.epoch) {
    if (!credential.rotate_mailbox(epoch, BigInt(EPOCH_OVERLAP))) return { refused: true };
    globalThis.refreshVeilPublication?.();
  }
  // Restart the observation window so the same seconds are not counted twice.
  return { sealed, epoch, refused: false, clock: new MonotonicClock() };
}

let pairing;
self.onmessage = async ({ data: { create, password, login, prepare, pair, hybrid } }) => {
  let db, profile, finish;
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
      const delay = pairing?.activation_delay(pair.document,BigInt(Math.floor(Date.now()/1000)));
      if (delay) await new Promise(resolve => setTimeout(resolve,delay*1000));
      if (!Number.isSafeInteger(pair.expires) || Date.now() >= pair.expires) return postMessage("expired");
      const record = pairing?.complete(password,pair.expected,pair.document,pair.pin,BigInt(Math.floor(Date.now()/1000)));
      if (!record) return postMessage("invalid");
      pairing.free();
      pairing = undefined;
      await access(db,record);
      return postMessage("linked");
    }
    if (create && old !== undefined) return postMessage("exists");
    if (!create && old === undefined) return postMessage("missing");
    const record = create ? await createMined(password, hybrid) : old;
    // The answer stays "invalid": callers and tests branch on it. The reason goes
    // to the console instead of into the answer - an earlier change put it in the
    // answer and broke an existing assertion that expected "invalid".
    if (!(record instanceof Uint8Array) || record.length > 16572) {
      console.error("profile: invalid record");
      return postMessage("invalid");
    }
    profile = unlock_profile(password, record);
    if (!profile) {
      console.error("profile: unlock refused");
      return postMessage("invalid");
    }
    const id = Array.from(profile.id(), (b) =>
      b.toString(16).padStart(2, "0"),
    ).join("");
    if (id.length !== 64) return postMessage("invalid");
    if (create) await access(db, record);
    if (!login) return postMessage(id);
    // The epoch checkpoint belongs to this profile: its key is derived from the
    // profile seed, so another profile cannot open the record. Load it before
    // delegating so the mailbox key is the one the checkpoint selects.
    const checkpointKey = profile.checkpoint_key();
    let epochState = await checkpoint(db, checkpointKey);
    if (epochState.refused) return postMessage("epoch:refused");
    let credential;
    try {
      credential = profile.delegate_from_checkpoint(
        BigInt(Math.floor(Date.now() / 1000)),
        epochState.sealed,
      );
    } catch { return postMessage("delegation"); }
    const groupPin = profile.device_group_pin();
    profile.free();
    profile = null;
    let epochClock = new MonotonicClock();
    // Accrue observed time once a minute. Rotation happens only when the epoch
    // actually moves, and a refused record is left untouched rather than repaired.
    const vaultDb = db;
    db = null; // From here the session owns the connection, including on failure.
    let saving = false, ended = false, epochTimer, expiryTimer;
    finish = reason => {
      if (ended) return;
      ended = true;
      clearTimeout(expiryTimer);
      clearInterval(epochTimer);
      self.onmessage = null;
      // Abort callbacks can synchronously re-enter the session.
      try { globalThis.stopVeil?.(); } finally {
        epochClock.free();
        credential.free();
        vaultDb.close();
        postMessage(reason);
        self.close();
      }
    };
    const sessionMs = Math.min(3600000, Number(credential.expires())*1000 - Date.now());
    const until = performance.now() + sessionMs;
    function active() {
      if (!ended && performance.now() >= until) finish("expired");
      return !ended;
    }
    if (!active()) return;
    expiryTimer = setTimeout(() => finish("expired"), sessionMs);
    epochTimer = setInterval(async () => {
      if (saving || !active()) return;
      saving = true;
      try {
        const next = await accrue(vaultDb, checkpointKey, epochState, epochClock, credential, active);
        if (!active()) {
          next?.clock?.free();
          return;
        }
        if (next.refused) return finish("epoch:refused");
        if (next.clock) {
          epochClock.free();
          epochClock = next.clock;
          delete next.clock;
        }
        epochState = next;
      } catch {
        finish("storage");
      } finally { saving = false; }
    }, 60000);
    // Keep native group policy independent of Flutter rendering and FFI.
    // On browsers without WasmGC, ordinary encrypted chats still work.
    try {
      if (groupPin) globalThis.xveilVerifyDeviceAuthority = verify_device_authority;
      const policy = await import("./protocol/space.mjs");
      const app = await policy.compileStreaming(fetch("./protocol/space.wasm"));
      (await app.instantiate({})).invokeMain();
    } catch { /* No signed channel preview without native policy. */ }
    if (!active()) return;
    await import("./discovery.js");
    if (!active()) return;
    self.onmessage = ({ data }) => {
      if (!active()) return;
      if (typeof data?.target === "string") globalThis.sendVeil(data.target, data.action, data.body);
      if (typeof data?.find === "string") globalThis.findVeil(data.find,data.selection);
      if (data?.clearSelection) globalThis.clearVeilSelection(data.selection);
      if (data === "network-restored") return globalThis.resumeVeilNetwork();
      if (data === "publish") globalThis.publishVeil();
    };
    // Storage is ready. Four serial WSS attempts can legitimately exceed
    // the UI's 30-second storage watchdog. Network deadlines now apply.
    postMessage({connecting:true});
    globalThis.startVeil(login.name, login.key, login.address, login.pin, (state,selection) => {
      if (!active()) return;
      if (state === "online") {
        const pk = btoa(String.fromCharCode(...credential.contact_public_key()));
        const algo = {0:"ed25519",3:"ed25519+falcon512",4:"ed25519+falcon1024"}[credential.master_algo()];
        postMessage({id, linked:credential.linked(), invite: "veil:bootstrap?pk=" + pk + "&a="+algo+"&nc="});
      }
      if (typeof state==="string" && (state.startsWith("lookup:") || state.startsWith("chat:")))
        return postMessage({dialogEvent:state,selection});
      postMessage(state === "invalid" ? "address" : state);
    }, credential, vaultDb, groupPin, login.fallback === true);
  } catch {
    if (finish) return finish("storage");
    postMessage("storage");
  } finally {
    profile?.free();
    db?.close();
  }
};
