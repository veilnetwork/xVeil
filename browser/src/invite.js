import { blake3 } from "@noble/hashes/blake3.js";
import { bytesToHex, hexToBytes } from "@noble/hashes/utils.js";

// Match BootstrapInvite.toUri. The native format contains raw standard
// base64 and '+' in algorithm names. URLSearchParams would corrupt both.
// The transport hint is never used to dial or to replace the pinned seed.
export function contactId(input) {
  if (typeof input !== "string" || input.length > 4096) return "";
  const text = input.trim();
  if (/^[0-9a-f]{64}$/i.test(text)) return text.toLowerCase();
  const scheme = "veil:bootstrap?";
  if (!text.startsWith(scheme)) return "";
  const fields = new Map();
  for (const pair of text.slice(scheme.length).split("&")) {
    const eq = pair.indexOf("=");
    const name = pair.slice(0, eq);
    if (!["pk", "nc", "a", "t", "t64"].includes(name) || eq < 1 || fields.has(name))
      return "";
    fields.set(name, pair.slice(eq + 1));
  }
  if (fields.has("t") && fields.has("t64")) return "";
  if (!fields.has("nc") || !fields.has("pk")) return "";
  try {
    const raw = atob(fields.get("pk"));
    if (btoa(raw) !== fields.get("pk") || btoa(atob(fields.get("nc"))) !== fields.get("nc"))
      return "";
    const algo = fields.get("a") ?? "ed25519";
    if (!(algo === "ed25519" && raw.length === 32) &&
        !(algo === "ed25519+falcon512" && raw.length === 929 && raw.charCodeAt(32) === 9) &&
        !(algo === "ed25519+falcon1024" && raw.length === 1825 && raw.charCodeAt(32) === 10))
      return "";
    return bytesToHex(blake3(Uint8Array.from(raw, c => c.charCodeAt(0))));
  } catch {
    return "";
  }
}

// Manual v1 only. A v2 offer requires the native online challenge.
// The signed document, not the URI fields, authorizes this device in WASM.
export function linkDocument(token, expected, now = Date.now()) {
  return linkGrant(token, expected, now)?.document;
}

export function linkGrant(token, expected, now = Date.now()) {
  if (!expected || typeof token !== "string" || token.length > 30038 ||
      !token.startsWith("veil:xveil-device?") || token.includes("#")) return;
  const p = new URLSearchParams(token.slice(token.indexOf("?")+1));
  if (new Set(p.keys()).size !== p.size || p.get("v") !== "1" ||
      ["pk","to","n"].some(k => p.has(k)) || p.get("src") !== expected ||
      contactId(p.get("invite")) !== expected ||
      !/^[0-9a-f]{64}$/.test(p.get("gid") ?? "") ||
      !/^[a-zA-Z0-9_-]{43}$/.test(p.get("mh") ?? "") ||
      !/^\d{13}$/.test(p.get("exp") ?? "") || Number(p.get("exp")) <= now) return;
  const doc = p.get("doc");
  if (!doc || doc.length > 21846 || !/^[a-zA-Z0-9_-]+$/.test(doc)) return;
  try {
    const decode = value => {
      const raw = atob(value.replaceAll("-", "+").replaceAll("_", "/"));
      if (btoa(raw).replaceAll("+","-").replaceAll("/","_").replace(/=+$/,"") !== value)
        throw Error("noncanonical encoding");
      return Uint8Array.from(raw, c=>c.charCodeAt(0));
    };
    const source = p.get("sd");
    if (source !== null && (!/^[0-9a-f]{64}$/.test(source) || /^0+$/.test(source))) return;
    const pin = new Uint8Array(96);
    pin.set(hexToBytes(p.get("gid")));
    pin.set(decode(p.get("mh")), 32);
    if (source) pin.set(hexToBytes(source), 64);
    return { document:decode(doc), pin, expires:Number(p.get("exp")) };
  } catch { return; }
}
