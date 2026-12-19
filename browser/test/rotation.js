import { ed25519 } from "@noble/curves/ed25519.js";
import { schnorr } from "@noble/curves/secp256k1.js";
import { sha256 } from "@noble/hashes/sha2.js";
import { bytesToHex } from "@noble/hashes/utils.js";
import fixture from "./fixture.json" with { type: "json" };

// One Veil node, a new Nostr author every epoch.
export function signedEndpoint(host, epoch, created_at = 1700000000 + epoch,
    d = fixture.tags[0][1], nodeSeed = 17) {
  const content = "wss://" + host + ".trycloudflare.com/ws";
  const seed = nodeSeed instanceof Uint8Array ? nodeSeed : new Uint8Array(32).fill(nodeSeed);
  const author = new Uint8Array(32).fill(epoch);
  const pubkey = bytesToHex(schnorr.getPublicKey(author));
  const signature = ed25519.sign(
    Buffer.from(["veil.wss.v1", d, created_at, content].join("\n")), seed,
  );
  const tags = [
    ["d", d], ["expiration", String(created_at + 300)],
    ["veil", bytesToHex(ed25519.getPublicKey(seed)), bytesToHex(signature)],
  ];
  const payload = JSON.stringify([0,pubkey,created_at,30078,tags,content]);
  const id = sha256(Buffer.from(payload));
  return {pubkey, created_at, kind:30078, tags, content, id:bytesToHex(id),
    sig:bytesToHex(schnorr.sign(id,author))};
}
