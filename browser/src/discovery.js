import { blake3 } from "@noble/hashes/blake3.js";
import { sha256 } from "@noble/hashes/sha2.js";
import {
  bytesToHex,
  hexToBytes,
  concatBytes,
  utf8ToBytes,
} from "@noble/hashes/utils.js";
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

export function valid(e, d, now = Math.floor(Date.now() / 1000)) {
  try {
    if (
      e.kind !== 30078 ||
      !Number.isSafeInteger(e.created_at) ||
      e.created_at > now + 60 ||
      e.created_at + 300 <= now ||
      typeof e.content !== "string" ||
      !/^wss:\/\/[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.trycloudflare\.com\/ws$/.test(
        e.content,
      ) ||
      JSON.stringify(e.tags) !==
        JSON.stringify([
          ["d", d],
          ["expiration", String(e.created_at + 300)],
        ])
    )
      return false;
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

export function newest(events, d) {
  const authors = new Map();
  for (const e of events) {
    if (valid(e, d) && (authors.get(e.pubkey)?.created_at ?? -1) < e.created_at)
      authors.set(e.pubkey, e);
  }
  return [...authors.values()]
    .sort((a, b) => b.created_at - a.created_at)
    .slice(0, 16);
}

export function query(relay, d, timeout = 4500, signal) {
  return new Promise((resolve) => {
    const list = [];
    const socket = new WebSocket(relay);
    const id = crypto.randomUUID();
    let count = 0;
    function done() {
      signal?.removeEventListener("abort", done);
      clearTimeout(timer);
      socket.onmessage = socket.onclose = socket.onerror = socket.onopen = null;
      socket.close();
      resolve(list);
    }
    const timer = setTimeout(done, timeout);
    if (signal?.aborted) return done();
    signal?.addEventListener("abort", done, {once:true});
    socket.onclose = socket.onerror = done;
    socket.onopen = () =>
      socket.send(
        JSON.stringify(["REQ", id, { kinds: [30078], "#d": [d], limit: 16 }]),
      );
    socket.onmessage = ({ data }) => {
      if (++count > 32 || typeof data !== "string" || data.length > 4096)
        return done();
      try {
        const [type, sub, event] = JSON.parse(data);
        if (sub !== id) return;
        if (type === "EVENT") list.push(event);
        if (type === "EOSE" || type === "CLOSED" || list.length >= 16) done();
      } catch {
        done();
      }
    };
  });
}
