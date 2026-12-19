import { bytesToHex, hexToBytes } from "@noble/hashes/utils.js";
import { sha256 } from "@noble/hashes/sha2.js";
import { snapshots } from "./spaces.js";

const encode = new TextEncoder();
const decode = new TextDecoder("utf-8",{fatal:true});

// No chat frames or receipts here. The remote device is authenticated by the
// transport, the roster by its own sovereign key, and each event by its writer.
export function deviceHistory(pin, local, identity, active, saved = {}) {
  const device = hexToBytes(local);
  const gid = bytesToHex(pin.subarray(0,32));
  const sources = new Map();
  let current = saved;
  let chats = {};
  function verify(bundle) {
    const data = JSON.stringify(bundle);
    if (encode.encode(data).length > 1048576) return;
    const result = globalThis.xveilDeviceHistory(data,pin,device,identity,active);
    if (!result) return;
    return JSON.parse(result);
  }
  if (saved.m) chats = verify(saved)?.chats ?? {};
  return {
    snapshot: () => JSON.stringify(current),
    peers: () => Object.keys(chats),
    messages: peer => chats[peer] ?? [],
    receive(packet) {
      if (packet.length <= 32 || packet.length > 6176) return false;
      const sender = bytesToHex(packet.subarray(0,32));
      if (sender === local) return false;
      let frame;
      try { frame = JSON.parse(decode.decode(packet.subarray(32))); }
      catch { return false; }
      if (!frame || ![24,25].includes(frame.t)) return false;
      if (!sources.has(sender)) {
        if (sources.size >= 8) return false;
        sources.set(sender,[snapshots(local),snapshots(identity)]);
      }
      const [byDevice,byIdentity] = sources.get(sender);
      const bundle = byDevice(frame) ?? byIdentity(frame);
      if (!bundle) return false;
      if (!bundle.m) {
        if (bundle.mid !== gid || !current.m ||
            bundle.mh !== bytesToHex(sha256(encode.encode(JSON.stringify(current.m)))).slice(0,32)) return false;
        bundle.m = current.m;
        bundle.c = current.c;
      }
      if (bundle.m.gid !== gid || current.c?.some((e,i)=>e.sig!==bundle.c[i]?.sig)) return false;
      const known = new Set((current.g??[]).map(row=>row.sig));
      const next = {m:bundle.m,c:bundle.c,g:[...(current.g??[]),
        ...bundle.g.filter(row=>!known.has(row?.sig))]};
      const checked = verify(next);
      if (!checked) return false;
      current = {m:next.m,c:next.c,g:checked.rows};
      chats = checked.chats;
      return true;
    },
  };
}
