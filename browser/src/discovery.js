import { blake3 } from "@noble/hashes/blake3.js";
import { sha256 } from "@noble/hashes/sha2.js";
import {
  bytesToHex,
  hexToBytes,
  concatBytes,
  utf8ToBytes,
} from "@noble/hashes/utils.js";
import { ed25519 } from "@noble/curves/ed25519.js";
import { schnorr } from "@noble/curves/secp256k1.js";

export function label(name, key = "") {
  if (!/^[a-z](?:[a-z0-9-]{0,62}[a-z0-9])?$/.test(name)) throw Error("network");
  if (utf8ToBytes(key).length > 256) throw Error("key");
  const bytes = utf8ToBytes(name);
  const size = new Uint8Array(8);
  new DataView(size.buffer).setBigUint64(0, BigInt(bytes.length));
  const prefix = "veil.bootstrap.nostr-rendezvous.";
  const input = key
    ? concatBytes(
        utf8ToBytes(prefix + "keyed.v1"),
        size,
        bytes,
        utf8ToBytes(key),
      )
    : concatBytes(utf8ToBytes(prefix + "named.v1"), bytes);
  return bytesToHex(blake3(input).slice(0, 16)) + ".wss.v1";
}

// Keep direct seeds consistent with Veil's signed endpoint publisher. Never
// let an advertisement cause a connection to a private or noncanonical IP.
function directSeed(url) {
  const match = /^wss:\/\/(\d{1,3}(?:\.\d{1,3}){3})\/ws$/.exec(url);
  if (!match) return false;
  const octets = match[1].split(".").map(Number);
  if (octets.some(x => x > 255) || octets.join(".") !== match[1]) return false;
  const [a,b,c] = octets;
  return !(a === 0 || a === 10 || a === 127 || a >= 224 ||
    (a === 100 && b >= 64 && b <= 127) || (a === 169 && b === 254) ||
    (a === 172 && b >= 16 && b <= 31) ||
    (a === 192 && ((b === 0 && (c === 0 || c === 2)) ||
      (b === 88 && c === 99) || b === 168)) ||
    (a === 198 && (b === 18 || b === 19 || (b === 51 && c === 100))) ||
    (a === 203 && b === 0 && c === 113));
}

export function valid(e, d, now = Math.floor(Date.now() / 1000), pin = "") {
  try {
    if (
      e.kind !== 30078 ||
      !Number.isSafeInteger(e.created_at) ||
      e.created_at > now + 60 ||
      e.created_at + 300 <= now ||
      typeof e.content !== "string" ||
      (!/^wss:\/\/[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.trycloudflare\.com\/ws$/.test(e.content) &&
        !(pin && directSeed(e.content))) ||
      !Array.isArray(e.tags) || ![2,3].includes(e.tags.length) ||
      JSON.stringify(e.tags.slice(0,2)) !==
        JSON.stringify([
          ["d", d],
          ["expiration", String(e.created_at + 300)],
        ])
    )
      return false;
    if (pin || e.tags.length === 3) {
      const tag=e.tags[2];
      if (!Array.isArray(tag) || tag.length!==3 || tag[0]!=="veil" ||
          typeof tag[1]!=="string" || typeof tag[2]!=="string" ||
          !/^[0-9a-f]{64}$/.test(tag[1]) || !/^[0-9a-f]{128}$/.test(tag[2])) return false;
      const pk=hexToBytes(tag[1]);
      if (pin && bytesToHex(blake3(pk))!==pin.toLowerCase()) return false;
      const message=utf8ToBytes(["veil.wss.v1",d,e.created_at,e.content].join("\n"));
      if (!ed25519.verify(hexToBytes(tag[2]),message,pk,{zip215:false})) return false;
    }
    const id = sha256(
      utf8ToBytes(
        JSON.stringify([0, e.pubkey, e.created_at, e.kind, e.tags, e.content]),
      ),
    );
    return (
      bytesToHex(id) === e.id &&
      schnorr.verify(hexToBytes(e.sig), id, hexToBytes(e.pubkey))
    );
  } catch {
    return false;
  }
}

// The newest record seen per signing node, kept across queries in this document.
//
// The per-worker comparison also covers diagnostics and repeated queries
// when persistent storage is unavailable or the bounded cache was evicted.
//
// It is a floor on created_at, not a claim about truth: a record must still pass
// `valid`, including the transport signature and the pin. Bounded so a long session
// cannot grow it without limit.
const seenFloor = new Map();
const SEEN_FLOOR_MAX = 256;

function newer(a, b) {
  return !b || a.created_at > b.created_at ||
    (a.created_at === b.created_at && a.id < b.id);
}

function raiseFloor(node, event) {
  if (!newer(event, seenFloor.get(node))) return;
  if (seenFloor.size >= SEEN_FLOOR_MAX && !seenFloor.has(node)) {
    seenFloor.delete(seenFloor.keys().next().value);
  }
  seenFloor.set(node, { created_at: event.created_at, id: event.id });
}

// Exported for tests: forget the floors, so a case starts from a clean slate.
export function resetSeenFloors() {
  seenFloor.clear();
}

export function newest(events, d, pin = "", preferred = "") {
  const authors = new Map();
  for (const e of events) {
    if (!valid(e, d, undefined, pin)) continue;
    // The Nostr author rotates by epoch. Group authenticated endpoints by
    // the key that signed the address, even when relays rewrap the event.
    const node = d + ":" + (e.tags[2] ? "veil:" + e.tags[2][1] : "nostr:" + e.pubkey);
    // A record older than one already seen for this node is a replay, even if it
    // arrives in a later query with the cache gone.
    const floor = seenFloor.get(node);
    if (floor && newer(floor, e)) continue;
    if (newer(e, authors.get(node))) authors.set(node, e);
  }
  for (const [node, e] of authors) raiseFloor(node, e);
  // Diagnostics also accept older discovery formats. Prefer a signed match
  // before truncating the list, but still require the pinned handshake.
  const selected = preferred && [...authors.values()].find(e =>
    e.tags[2] && bytesToHex(blake3(hexToBytes(e.tags[2][1]))) === preferred.toLowerCase());
  return [...authors.values()]
    .sort((a, b) => Number(b === selected) - Number(a === selected) || b.created_at - a.created_at)
    .slice(0, 16);
}

// A manual URL always has exactly one expected identity. Never discard an
// invalid entry to silently turn a pinned login into an unpinned check.
export function seedPins(value, manual = false) {
  if (value === "") return [];
  if (typeof value !== "string" || value.length > 512) return null;
  const ids = value.trim().toLowerCase().split(/\s+/);
  if (ids.length > (manual ? 1 : 4) || ids.some(id => !/^[a-f0-9]{64}$/.test(id))) return null;
  return [...new Set(ids)];
}

// Bind addresses before dialing. A repeated ID may represent independent
// paths to one node, so never deduplicate the list of IDs by itself.
export function manualRoutes(value, rawPins, previous) {
  if (typeof value !== "string" || value.length > 4096) return {error:"invalid"};
  const addresses = value.split(/\r?\n/);
  if (addresses.length > 4) return {error:"invalid"};
  if (typeof rawPins !== "string" || rawPins.length > 512) return {error:"badpin"};
  const pins = rawPins.trim().toLowerCase().split(/\s+/);
  if ((pins.length !== 1 && pins.length !== addresses.length) ||
      (!(addresses.length === 1 && rawPins === "") &&
       pins.some(id => !/^[a-f0-9]{64}$/.test(id)))) return {error:"badpin"};
  const routes = [];
  for (const [i, line] of addresses.entries()) {
    const address = line.trim();
    if (!/^wss:\/\/[^\s\\/?#@]+\/ws$/i.test(address)) return {error:"invalid"};
    let url;
    try {
      url = new URL(address);
    } catch {
      return {error:"invalid"};
    }
    if (url.pathname !== "/ws" || routes.some(r => r.url === url.href)) return {error:"invalid"};
    routes.push({url:url.href, pin:pins[i] ?? pins[0]});
  }
  const start = routes.findIndex(r=>r.url===previous?.url && r.pin===previous.pin)+1;
  return {routes:routes.slice(start).concat(routes.slice(0,start))};
}

function advertisedPin(e) {
  const key = e?.tags?.[2]?.[1];
  return typeof key === "string" && /^[0-9a-f]{64}$/.test(key)
    ? bytesToHex(blake3(hexToBytes(key))) : "";
}

// Select independently per trusted signing key. An unrelated node's newer
// timestamp must never displace a backup or bind its URL to another pin.
export function trustedSeeds(events, d, pins, disconnected) {
  const groups = new Map(pins.map(pin => [pin, []]));
  for (const e of events) groups.get(advertisedPin(e))?.push(e);
  const candidates = [];
  for (const [pin, group] of groups) {
    const [event] = newest(group, d, pin);
    if (event) candidates.push({pin, event});
  }
  // A tunnel can authenticate successfully and then repeatedly drop the
  // session. Give every other pin a turn before reusing that same route.
  // A newly signed replacement address retains its original priority.
  if (disconnected) {
    const index = candidates.findIndex(({pin, event}) =>
      disconnected.pin === pin && disconnected.url === event.content);
    if (index >= 0) return candidates.slice(index+1).concat(candidates.slice(0,index+1));
  }
  return candidates;
}

// Merge atomically across tabs. The encrypted entry is only a source of
// candidates. Recheck both signatures, network label, pin and expiry on every
// read. Relay extensions, manual addresses and network secrets stay out.
export async function savedSeeds(session, d, pins, live) {
  if (!session?.credential || !pins.length || session.signal.aborted) return live;
  const {db,credential} = session;
  let candidates = live;
  try {
    await new Promise((resolve,reject)=>{
      const tx = db.transaction("vault","readwrite");
      const store = tx.objectStore("vault");
      const key = "seed-cache.v1";
      const req = store.get(key);
      tx.oncomplete = resolve;
      tx.onabort = reject;
      req.onsuccess = () => {
        if (session.signal.aborted) return;
        try {
          const raw = req.result;
          let previous = [];
          if (raw instanceof Uint8Array && raw.length <= 16424) {
            const json = credential.open_routes(raw);
            if (json) {
              const list = JSON.parse(json);
              if (Array.isArray(list)) previous = list.slice(0,16);
            }
          }
          candidates = trustedSeeds([...live,...previous],d,pins).map(c=>c.event);
          const now = Math.floor(Date.now()/1000);
          const others = previous.filter(e=>e.created_at+300 > now &&
            (e.tags[0][1] !== d || !pins.includes(advertisedPin(e))));
          const next = [...candidates,...others].slice(0,16).map(
            ({id,pubkey,kind,tags,created_at,content,sig})=>({id,pubkey,kind,tags,created_at,content,sig}));
          if (!next.length) {
            if (raw !== undefined) store.delete(key);
            return;
          }
          const encoded = JSON.stringify(next);
          if (encoded === JSON.stringify(previous)) return;
          const sealed = credential.seal_routes(encoded);
          if (sealed) store.put(sealed,key);
        } catch { tx.abort(); }
      };
    });
  } catch {
    // A missing cache or insufficient disk space must not disable live discovery.
  }
  return candidates;
}

export function query(relay, d, timeout = 4500, signal, preferred = "") {
  if (signal?.aborted) return Promise.resolve({events:[], complete:false});
  // The node ID never enters the relay filter. Search a larger bounded
  // window locally when looking for a specific seed. Only newest() can
  // admit an event after verifying both signatures and the time window.
  const wanted = new Set(Array.isArray(preferred) ? preferred : preferred ? [preferred.toLowerCase()] : []);
  const limit = wanted.size ? 64 : 16;
  return new Promise((resolve) => {
    const list = [];
    const socket = new WebSocket(relay);
    const id = crypto.randomUUID();
    let count = 0, events = 0;
    let complete = false;
    function done() {
      signal?.removeEventListener("abort", done);
      clearTimeout(timer);
      socket.onmessage = socket.onclose = socket.onerror = socket.onopen = null;
      socket.close();
      // A broken stream can still yield individually signed events, but
      // cannot establish that the relay returned an empty set.
      resolve({events:list, complete});
    }
    const timer = setTimeout(done, timeout);
    if (signal?.aborted) return done();
    signal?.addEventListener("abort", done, {once:true});
    socket.onclose = socket.onerror = done;
    socket.onopen = () => {
      try {
        socket.send(JSON.stringify(["REQ", id, { kinds: [30078], "#d": [d], limit }]));
      } catch {
        done();
      }
    };
    socket.onmessage = ({ data }) => {
      if (++count > limit + 16 || typeof data !== "string" || data.length > 4096)
        return done();
      try {
        const [type, sub, event] = JSON.parse(data);
        if (sub !== id) return;
        if (type === "EVENT") {
          events++;
          if (events <= 16 || wanted.has(advertisedPin(event))) {
            list.push(event);
          }
        }
        complete = type === "EOSE" || events >= limit;
        if (complete || type === "CLOSED") done();
      } catch {
        done();
      }
    };
  });
}
