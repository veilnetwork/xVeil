import { blake3 } from "@noble/hashes/blake3.js";
import { bytesToHex } from "@noble/hashes/utils.js";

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
