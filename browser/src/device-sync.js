import { bytesToHex, hexToBytes } from "@noble/hashes/utils.js";
import { manifest, validate } from "./content.js";
import { sha256 } from "@noble/hashes/sha2.js";
import { groupFrames, snapshots } from "./spaces.js";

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
  let policy = saved.m && verify(saved);
  if (policy) chats = policy.chats;
  const source = pin.slice(64,96);
  const base64 = bytes => btoa(String.fromCharCode(...bytes));
  return {
    snapshot: () => JSON.stringify(current),
    peers: () => Object.keys(chats),
    messages: peer => chats[peer] ?? [],
    canServe: sender => policy?.members?.includes(identity) && sender===bytesToHex(source) && sender!==local && source.some(Boolean),
    // Send only completed sends to the source named in the grant.
    // Never let the native client enqueue the user's message for a second send.
    mirror(peer, line, pk, sign) {
      if (!policy?.members?.includes(identity) || !source.some(Boolean) ||
          bytesToHex(source)===local || !line.mine || !line.delivered ||
          line.expired || !line.b ||
          !/^[a-f0-9]{64}$/.test(peer)) return;
      const file = line.data ? manifest(line.b, Uint8Array.from(atob(line.data),
        c=>c.charCodeAt(0)),line.i,line.s) : line.manifest;
      if ((line.data || line.manifest) && (!validate(file) || file.name!==line.b ||
          file.mid!==line.i || (line.manifest && !line.slot))) return;
      const seq = current.next ?? 0;
      if (!Number.isSafeInteger(seq) || seq<0 || seq>=2147483647) return;
      const body = JSON.stringify({v:1,k:"msgMirror",id:line.i,ts:line.s,
        p:{peer,dir:"outgoing",body:line.b,st:"delivered",
          ...(file ? {cid:file.id,fname:file.name,fsize:file.size} : {})}});
      const row = {gid,author:identity,seq,prev:"",body,pv:policy.pv,ts:line.s};
      if (file) row.att={k:"file",d:"AA==",w:1,h:1,cid:file.id};
      const sig = sign(encode.encode(JSON.stringify(row)));
      if (!sig) return;
      const delta = {mid:gid,mh:bytesToHex(pin.slice(32,48)),c:[],
        g:[{...row,sig:base64(sig),apk:base64(pk)}]};
      const frames = groupFrames(delta,bytesToHex(source));
      const updated = {...current,next:seq+1};
      if (encode.encode(JSON.stringify(updated)).length > 1048576) return;
      current = updated;
      return {source, cid:file?.id, packets:frames.map(f=>encode.encode(JSON.stringify(f)))};
    },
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
      const next = {m:bundle.m,c:bundle.c,next:current.next,g:[...(current.g??[]),
        ...bundle.g.filter(row=>!known.has(row?.sig))]};
      let checked = verify(next);
      if (!checked) {
        // The signed control prefix can outgrow a full message journal.
        // Only a verified removal of THIS device can discard its history.
        if (next.c.length <= (current.c?.length ?? 0)) return false;
        checked = verify({...next,g:[]});
        if (!checked?.removed) return false;
      }
      policy = checked;
      current = {m:next.m,c:next.c,g:checked.rows,next:current.next};
      chats = checked.chats;
      return true;
    },
  };
}
