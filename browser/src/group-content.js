// The two pieces a browser needs to fetch group content, and nothing more.
//
// Group pulls ride the SAME piece transport as 1:1: wire kinds groupContentManifest=40,
// pieceRequest=15, pieceChunk=16, which content.js already speaks. What is separate is
// the admission: a holder answers only a member who sent a signed request, and the
// requester must have opened its own (peer, cid) pull scope BEFORE that request leaves,
// or the answer is dropped on arrival.
//
// That ordering is the native one: messaging_group_content.dart:42-56 calls
// allowGroupPullSources(request.contentId, [dst]) before enqueueing the frame. This
// mirrors it, including rolling the scope back if the send fails - a scope left open for
// a request that never left would admit an answer nobody asked for.
//
// The signed bytes come from the WASM canonical encoder, which is checked byte for byte
// against GroupContentRequest.canonicalBytes (test/content-request-native.test.js).
// Signing is injected: this module holds no key.

// kind 26 in wire_envelope.dart. The body is the request JSON, not a nested string.
const GROUP_CONTENT_REQUEST = 26;

// Bounded, elapsed-based leases, as the native maps are. A lease is not a calendar
// claim: it only says "we asked recently enough to still accept the answer".
const LEASE_MS = 10 * 60 * 1000;
const MAX_LEASES = 256;

export function groupPullScope() {
  const leases = new Map();
  const key = (peer, cid) => `${peer}|${cid}`;

  function prune(now) {
    for (const [k, exp] of leases) if (exp <= now) leases.delete(k);
  }

  return {
    // Called before the request is written. Bounded so a long session cannot grow it.
    open(peer, cid, now) {
      prune(now);
      if (leases.size >= MAX_LEASES && !leases.has(key(peer, cid))) {
        leases.delete(leases.keys().next().value);
      }
      leases.set(key(peer, cid), now + LEASE_MS);
    },
    close(peer, cid) {
      leases.delete(key(peer, cid));
    },
    allowed(peer, cid, now) {
      prune(now);
      return (leases.get(key(peer, cid)) ?? 0) > now;
    },
    size: () => leases.size,
  };
}

// Send one signed group content request. Returns false without opening a lasting scope
// if anything is refused, so a failed send cannot leave an admission behind.
export function requestGroupContent({
  gid,
  cid,
  requester,
  nonce,
  tsMs,
  channelId,
  channelEpoch,
  pubKey,
  canonical,
  sign,
  holder,
  scope,
  write,
  now,
}) {
  let bytes;
  try {
    bytes = canonical(gid, cid, requester, nonce, tsMs, channelId, channelEpoch, pubKey);
  } catch {
    return false;
  }
  const signature = sign(bytes);
  if (!(signature instanceof Uint8Array) || signature.length !== 64) return false;
  const b64 = (u8) => btoa(String.fromCharCode(...u8));
  // JSON.stringify cannot serialize a BigInt, and the callers pass u64 fields as
  // BigInt for the wasm boundary. The wire number is the same integer.
  const ts = Number(tsMs);
  if (!Number.isSafeInteger(ts) || ts < 0) return false;
  const cep = channelEpoch == null ? undefined : Number(channelEpoch);
  if (cep !== undefined && (!Number.isSafeInteger(cep) || cep <= 0)) return false;
  const request = {
    gid,
    cid,
    req: requester,
    n: nonce,
    ts,
    ...(channelId == null ? {} : { chid: channelId, cep }),
    sig: b64(signature),
    apk: b64(pubKey),
  };
  // Scope first, exactly as the native sender does.
  scope.open(holder, cid, now);
  if (!write({ t: GROUP_CONTENT_REQUEST, v: 2, b: JSON.stringify(request) })) {
    scope.close(holder, cid);
    return false;
  }
  return true;
}
