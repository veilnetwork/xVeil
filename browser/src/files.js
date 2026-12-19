const limit = 128 * 1024;
const chunk = 4000;
const validId = /^[a-zA-Z0-9_-]{1,128}$/;
const validSize = n => Number.isInteger(n) && n > 0 && n <= limit;
export const filename = name => typeof name === "string" && name.length <= 180 &&
  !/[\x00-\x1f\x7f/\\:\u202a-\u202e\u2066-\u2069]/.test(name) &&
  name.trim() && !/^\.+$/.test(name) ? name : "attachment.bin";

export function encode(bytes) {
  let binary = "";
  for (let offset=0; offset<bytes.length; offset+=chunk)
    binary += String.fromCharCode(...bytes.subarray(offset,offset+chunk));
  return btoa(binary);
}

export function outgoing(body, tid, s, write) {
  let data, name;
  try {
    const file = JSON.parse(body);
    if (typeof file.data !== "string" || file.data.length > 4*Math.ceil(limit/3)) return;
    data = atob(file.data);
    name = filename(file.name);
  } catch { return; }
  if (!validSize(data.length)) return;
  const count = Math.ceil(data.length/chunk);
  if (!write({t:3,b:JSON.stringify({tid,name,size:data.length,count,s})})) return;
  for (let i=0; i<count; i++) {
    const d = btoa(data.slice(i*chunk,(i+1)*chunk));
    if (!write({t:4,b:JSON.stringify({tid,i,total:count,d})}))
      throw Error("incomplete staged file");
  }
  return {i:tid,s,b:name,data:btoa(data),mine:true,delivered:false};
}

// Incomplete files stay in memory only. Never allocate based on the peer's
// declared size without checking the count and the length of every part.
export function receiver() {
  const transfers = new Map();
  return (m, seen, acknowledge) => {
    let part;
    try { part = JSON.parse(m.b); } catch { return; }
    const tid = part?.tid;
    if (typeof tid !== "string" || !validId.test(tid)) return;
    const now = performance.now();
    for (const [id, file] of transfers)
      if (now-file.started > 120000) transfers.delete(id);
    if (m.t === 3) {
      const {size,count,name} = part;
      if (!validSize(size) || count !== Math.ceil(size/chunk) || part.cid != null) return;
      if (seen.has(tid)) return acknowledge(tid);
      if (transfers.size < 2 && !transfers.has(tid))
        transfers.set(tid,{size,count,name:filename(name),started:now,parts:new Map()});
      return;
    }
    const file = transfers.get(tid);
    const {i,total,d} = part;
    if (!file || total !== file.count || !Number.isInteger(i) || i<0 || i>=total ||
        file.parts.has(i) || typeof d !== "string" || d.length > 5336) return;
    let bytes;
    try { bytes = atob(d); } catch { return; }
    if (bytes.length !== Math.min(chunk,file.size-i*chunk)) return;
    file.parts.set(i,bytes);
    if (file.parts.size !== total) return;
    transfers.delete(tid);
    let data = "";
    for (let n=0;n<total;n++) data += file.parts.get(n);
    return {i:tid,s:Date.now(),mine:false,b:file.name,data:btoa(data)};
  };
}

if (typeof document !== "undefined") {
  globalThis.pickVeilFile = async (channelImage = false) => {
    const input = document.createElement("input");
    input.type = "file";
    if (channelImage) input.accept = "image/png,image/jpeg,image/webp";
    const file = await new Promise(resolve => {
      input.onchange = () => resolve(input.files?.[0]);
      input.oncancel = () => resolve();
      input.click();
    });
    if (!file) return "";
    if (!file.size || file.size > 16*1024*1024) return "size";
    if (channelImage) {
      if (!["image/png","image/jpeg","image/webp"].includes(file.type)) return "size";
      const bitmap = await createImageBitmap(file);
      try {
        // The entire signed channel chain has to fit in the local snapshot.
        const canvas = document.createElement("canvas");
        for (const side of [640, 384, 240, 160, 96]) {
          const scale = Math.min(1, side / Math.max(bitmap.width, bitmap.height));
          canvas.width = Math.max(1, Math.round(bitmap.width * scale));
          canvas.height = Math.max(1, Math.round(bitmap.height * scale));
          canvas.getContext("2d").drawImage(bitmap, 0, 0, canvas.width, canvas.height);
          const data = canvas.toDataURL("image/jpeg", 0.8).split(",")[1];
          if (data && data.length <= 16384)
            return JSON.stringify({width:canvas.width,height:canvas.height,data});
        }
        return "size";
      } finally { bitmap.close(); }
    }
    return JSON.stringify({large:file.size>limit,name:filename(file.name),data:encode(new Uint8Array(await file.arrayBuffer()))});
  };
  globalThis.saveVeilFile = (name,data) => {
    const bytes = data instanceof Uint8Array ? data : Uint8Array.from(atob(data), c=>c.charCodeAt(0));
    const a = document.createElement("a");
    a.href = URL.createObjectURL(new Blob([bytes],{type:"application/octet-stream"}));
    a.download = filename(name);
    a.click();
    setTimeout(()=>URL.revokeObjectURL(a.href),30000);
  };
}

export async function readArchive(owner, peer, password, signal) {
  const input = document.createElement("input");
  input.type = "file";
  const file = await new Promise(resolve => {
    input.onchange = () => resolve(input.files?.[0]);
    input.oncancel = () => resolve();
    signal.addEventListener("abort", () => resolve(), {once:true});
    input.click();
  });
  if (!file || signal.aborted) return "cancel";
  if (!file.size || file.size > 32*1024*1024) return "";
  const bytes = new Uint8Array(await file.arrayBuffer());
  let worker, timer;
  try {
    if (signal.aborted) return "cancel";
    worker = new Worker("./history-worker.js",{type:"module"});
    return await new Promise(resolve => {
      signal.addEventListener("abort", () => resolve("cancel"), {once:true});
      worker.onmessage = e => resolve(e.data);
      worker.onerror = () => resolve("");
      timer = setTimeout(()=>resolve(""),60000);
      worker.postMessage({bytes,owner,peer,password},[bytes.buffer]);
    });
  } finally {
    if (bytes.byteLength) bytes.fill(0);
    clearTimeout(timer);
    worker?.terminate();
  }
}
