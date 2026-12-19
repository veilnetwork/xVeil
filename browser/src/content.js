import { sha256 } from "@noble/hashes/sha2.js";
import { bytesToHex, hexToBytes, utf8ToBytes } from "@noble/hashes/utils.js";
import { filename, encode } from "./files.js";

const max = 16 * 1024 * 1024;
const hash = (data) => bytesToHex(sha256(data));
const binary = (text) => Uint8Array.from(atob(text), (c) => c.charCodeAt(0));
const packet = (t, body) => ({ t, v: 2, b: JSON.stringify(body) });

// lib/domain/content_manifest.dart, ContentManifest.computeContentId.
// Only the geometry, original name and hashes are part of the content ID.
function address({ name, size, ps, ph }) {
  const label = utf8ToBytes(name);
  const bytes = new Uint8Array(20 + label.length + ph.length / 2);
  const view = new DataView(bytes.buffer);
  view.setUint32(0, label.length, true);
  bytes.set(label, 4);
  view.setBigUint64(4 + label.length, BigInt(size), true);
  view.setUint32(12 + label.length, ps, true);
  view.setUint32(16 + label.length, ph.length / 64, true);
  bytes.set(hexToBytes(ph), 20 + label.length);
  return hash(bytes);
}
export function manifest(name, bytes, mid, mts, ps = 262144) {
  if (!Number.isInteger(ps) || ps<1 || ps>max || bytes.length>64*ps) return;
  const size = bytes.length,
    cb = 4096;
  if (!size || size > max) return;
  let ph = "";
  for (let i = 0; i < size; i += ps) ph += hash(bytes.subarray(i, i + ps));
  return {
    name,
    size,
    ps,
    cb,
    ph,
    mid,
    mts,
    id: address({ name, size, ps, ph }),
  };
}
export function validate(m) {
  if (
    !m ||
    typeof m.name !== "string" ||
    filename(m.name) !== m.name ||
    !Number.isInteger(m.size) ||
    m.size < 1 ||
    m.size > max ||
    !Number.isInteger(m.ps) ||
    m.ps < 1 ||
    m.ps > max ||
    !Number.isInteger(m.cb) ||
    m.cb < 256 ||
    m.cb > 4096 ||
    typeof m.ph !== "string" ||
    m.ph.length > 4096 ||
    m.ph.length !== 64 * Math.ceil(m.size / m.ps) ||
    !/^[0-9a-f]+$/.test(m.ph) ||
    typeof m.mid !== "string" ||
    !/^[a-zA-Z0-9_-]{1,128}$/.test(m.mid) ||
    m.id !== address(m)
  )
    return;
  const { name, size, ps, cb, ph, id, mid } = m;
  return { name, size, ps, cb, ph, id, mid };
}
const count = (m, p) => Math.ceil(Math.min(m.ps, m.size - p * m.ps) / m.cb);
function* requested(m, req) {
  const n = m.ph.length / 64;
  if (req.bm != null && (typeof req.bm !== "object" || Array.isArray(req.bm)))
    return;
  if (req.idx != null && !Array.isArray(req.idx)) return;
  for (let p = 0; p < n; p++) {
    let bitmap;
    if (req.bm != null) {
      if (typeof req.bm[p] !== "string") continue;
      try {
        bitmap = binary(req.bm[p]);
      } catch {
        continue;
      }
    } else if (req.idx && !req.idx.includes(p)) continue;
    for (let c = 0; c < count(m, p); c++)
      if (!bitmap || bitmap[c >> 3] & (1 << (c & 7))) yield [p, c];
  }
}

// Group manifests have their own wire kind and never become a direct chat
// offer, a saved chat attachment or an application read receipt.
export function content(lines, history, write, append, show, notify, admit, group) {
  let download,
    upload,
    cache,
    lastRead = -Infinity,
    cacheTimer;
  function cacheUpload(slot, bytes) {
    clearTimeout(cacheTimer);
    cache = { slot, bytes };
    cacheTimer = setTimeout(() => {
      cache = undefined;
    }, 3000);
    cacheTimer.unref?.();
  }
  function store(m, data) {
    // Random local slots keep the cleartext file hash out of IndexedDB keys.
    const slot = crypto.randomUUID();
    history.stageFile(slot, data);
    for (const line of [...lines].reverse()) {
      if (line.manifest?.mid === m.mid) {
        if (line.slot) history.stageFile(line.slot, null);
        delete line.expired;
        line.slot = slot;
        return;
      }
    }
  }
  function clean(removed) {
    if (removed?.slot) history.stageFile(removed.slot, null);
    let used = 0;
    for (const line of [...lines].reverse()) {
      if (!line.slot) continue;
      if ((used += line.manifest.size) > 2 * max) {
        history.stageFile(line.slot, null);
        delete line.slot;
        line.expired = true;
      }
    }
  }
  function request() {
    const { m, parts, p } = download;
    const mask = new Uint8Array(Math.ceil(count(m, p) / 8));
    // A whole piece can exhaust the socket queue while the journal commits.
    // Ask for a bounded window even if the peer can serve the entire file.
    const outstanding = new Set();
    for (let i = 0; i < count(m, p) && outstanding.size < 16; i++) {
      if (parts.has(i)) continue;
      outstanding.add(i);
      mask[i >> 3] |= 1 << (i & 7);
    }
    download.outstanding = outstanding;
    download.next = performance.now() + 4000;
    return write(packet(15, { cid: m.id, bm: { [p]: encode(mask) } }));
  }
  function action(kind, body, i, s) {
    if (kind === "offer") {
      let bytes, name;
      try {
        const f = JSON.parse(body);
        if (
          typeof f.data !== "string" ||
          f.data.length > 4 * Math.ceil(max / 3)
        )
          return false;
        bytes = binary(f.data);
        name = filename(f.name);
      } catch {
        return false;
      }
      const m = manifest(name, bytes, i, s);
      if (!m || !write(packet(14, m))) return false;
      append({ i, s, b: name, mine: true, manifest: m }, false);
      store(m, bytes);
      clean();
      show();
      return true;
    }
    const line = lines.find((l) => l.i === body && l.manifest);
    if (!line || line.mine || line.slot) return false;
    if (kind === "cancel" && download?.m.mid === body) {
      download = undefined;
      show();
      return true;
    }
    if (kind !== "fetch" || download) return false;
    return start(line.manifest,false);
  }
  function start(m, scoped) {
    download = {
      scoped,
      m,
      p: 0,
      data: new Uint8Array(m.size),
      parts: new Set(),
      tries: 0,
    };
    if (!request()) {
      download = undefined;
      return false;
    }
    show();
    return true;
  }
  function receive(frame) {
    if (frame.v !== 2) return false;
    let r;
    try {
      r = JSON.parse(frame.b);
    } catch {
      return false;
    }
    if (frame.t === 40) {
      if (download || !group?.allowed(r?.id)) return false;
      const m = validate({...r,mid:r.id});
      if (m) start(m,true);
      return false;
    }
    if (frame.t === 14) {
      const m = validate(r);
      if (!m) return false;
      const old = lines.find((l) => l.i === m.mid);
      if (old && (old.mine || old.manifest?.id !== m.id)) return false;
      if (!old && admit && !admit(m)) return false;
      if (!old)
        append({
          i: m.mid,
          s: Date.now(),
          mine: false,
          manifest: m,
          b: m.name,
        });
      write({ t: 5, b: "", i: m.mid });
      return !old;
    }
    if (frame.t === 15) {
      if (upload) return false;
      const line = lines.find(
        (l) => l.mine && l.slot && l.manifest.id === r?.cid,
      );
      if (!line) return false;
      const iterator = requested(line.manifest, r),
        next = iterator.next();
      if (next.done) return false;
      const bytes = cache?.slot === line.slot ? cache.bytes : undefined;
      if (bytes || performance.now() - lastRead >= 150)
        upload = { line, iterator, next, bytes };
      return false;
    }
    if (!download || r?.cid !== download.m.id) return false;
    const { m, p, parts, data, scoped } = download;
    if (scoped && !group.allowed(m.id)) {
      download = undefined;
      return false;
    }
    if (
      r.p !== p ||
      r.n !== count(m, p) ||
      !Number.isInteger(r.c) ||
      r.c < 0 ||
      r.c >= r.n ||
      !download.outstanding.has(r.c) ||
      typeof r.d !== "string"
    )
      return false;
    const offset = p * m.ps + r.c * m.cb;
    let bytes;
    try {
      bytes = binary(r.d);
    } catch {
      return false;
    }
    if (bytes.length !== Math.min(m.cb, m.size - offset, m.ps - r.c * m.cb))
      return false;
    data.set(bytes, offset);
    parts.add(r.c);
    download.outstanding.delete(r.c);
    download.next = performance.now() + 4000;
    if (download.outstanding.size) return false;
    if (parts.size !== r.n) {
      request();
      return false;
    }
    if (
      hash(data.subarray(p * m.ps, (p + 1) * m.ps)) !==
      m.ph.slice(64 * p, 64 * p + 64)
    ) {
      parts.clear();
      download.next = 0;
      return false;
    }
    if (++download.p < m.ph.length / 64) {
      parts.clear();
      download.tries = 0;
      request();
    } else {
      download = undefined;
      if (scoped) group.complete(m,data);
      else if (lines.some((l) => l.manifest === m)) {
        store(m, data);
        clean();
        write({ t: 5, b: "", i: m.mid });
      }
    }
    show();
    return false;
  }
  async function pump() {
    let dirty = false;
    if (download?.scoped && !group.allowed(download.m.id)) download=undefined;
    if (download && performance.now() >= download.next) {
      if (++download.tries > 5) {
        download = undefined;
        show();
        notify("chat:failed");
      } else request();
      dirty = true;
    }
    if (upload) {
      const { line, iterator } = upload;
      if (!line.slot || !lines.includes(line)) {
        upload = undefined;
        return dirty;
      }
      const m = line.manifest;
      if (!upload.bytes) {
        lastRead = performance.now();
        upload.bytes = await history.readFile(line.slot);
        if (!upload.bytes) {
          upload = undefined;
          return dirty;
        }
      }
      for (let j = 0; j < 4; j++) {
        const next = upload.next;
        if (next.done) {
          upload = undefined;
          break;
        }
        const [p, c] = next.value,
          start = p * m.ps + c * m.cb;
        const d = encode(
          upload.bytes.subarray(start, Math.min(start + m.cb, (p + 1) * m.ps)),
        );
        if (!write(packet(16, { cid: m.id, p, c, n: count(m, p), d }))) {
          upload.next = next;
          break;
        }
        upload.next = iterator.next();
        dirty = true;
        if (upload.next.done) {
          cacheUpload(line.slot, upload.bytes);
          upload = undefined;
          break;
        }
      }
    }
    return dirty;
  }
  return {
    action,
    receive,
    pump,
    clean,
    cancelScoped() {
      if (download?.scoped) download=undefined;
    },
    active: () => !!upload || !!download,
    progress: () =>
      download && {
        id: download.m.mid,
        percent: Math.floor(
          (100 * download.p * download.m.ps) / download.m.size,
        ),
      },
  };
}
