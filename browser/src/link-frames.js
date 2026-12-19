import { sha256 } from "@noble/hashes/sha2.js";
import { bytesToHex } from "@noble/hashes/utils.js";
import { linkGrant } from "./invite.js";

// Scoped to a single camera dialog. Only the complete, unchanged URI goes
// through the usual identity, expiry and (on submission) signature checks.
export function linkFrames(expected) {
  let digest, count;
  const parts = new Map();
  return text => {
    if (typeof text !== "string" || text.length > 566) return;
    const match = /^veil:link-qr1:([a-f0-9]{64}):(0|[1-9]\d?):([1-9]\d?):([!-~]{1,480})$/.exec(text);
    if (!match) return;
    const [,hash,i,n,body] = match;
    const index = Number(i), total = Number(n);
    if (total > 63 || total < 2 || index >= total ||
        (index < total - 1 && body.length !== 480) ||
        index * 480 + body.length > 30038 ||
        (digest && (hash !== digest || total !== count))) return;
    digest = hash;
    count = total;
    if (parts.has(index) && parts.get(index) !== body) return;
    parts.set(index, body);
    if (parts.size < count) return {received:parts.size, count};
    const uri = Array.from({length:count}, (_,j) => parts.get(j)).join("");
    parts.clear();
    digest = undefined;
    if (bytesToHex(sha256(new TextEncoder().encode(uri))) !== hash ||
        !linkGrant(uri, expected)) return;
    return {uri};
  };
}
