// Each import gets fresh, ordered file keys in a namespace that cannot
// collide with UUID attachment IDs. Only the authenticated checkpoint names
// these parts. Journal commits their replacement and the checkpoint together.
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", {fatal:true});
const chunk = 4 * 1024 * 1024;
const limit = 32 * 1024 * 1024;

function parse(text) {
  const rows = JSON.parse(text);
  if (!Array.isArray(rows) || rows.length > 50000 || rows.some(r =>
    typeof r?.b !== "string" || typeof r.mine !== "boolean" ||
    !Number.isSafeInteger(r.s))) throw Error("archive rows");
  return rows.map(({s,mine,b}) => ({s,mine,b}));
}

export function chatArchive(saved, history, notify) {
  let inline = saved.archive;
  let parts = saved.archiveParts ?? [];
  if (!Array.isArray(parts) || parts.length > limit / chunk ||
      parts.some(id => typeof id !== "string" || !/^----[a-f0-9]{32}$/.test(id)) ||
      (parts.length && inline)) throw Error("archive manifest");

  function show(rows) {
    notify("chat:archive:" + JSON.stringify(rows));
  }

  return {
    snapshot() {
      if (parts.length) return {archiveParts:parts};
      return inline?.length ? {archive:inline} : {};
    },
    replace(text) {
      if (typeof text !== "string" || text.length > limit) return false;
      let rows;
      try { rows = parse(text); } catch { return false; }
      const bytes = encoder.encode(JSON.stringify(rows));
      if (bytes.length > limit) return false;
      const next = [];
      if (rows.length > 100 || bytes.length > 60000) {
        for (let offset = 0; offset < bytes.length; offset += chunk) {
          const id = "----" + crypto.randomUUID().replaceAll("-", "");
          history.stageFile(id, bytes.subarray(offset, offset + chunk));
          next.push(id);
        }
      }
      for (const id of parts) history.stageFile(id, null);
      parts = next;
      inline = next.length ? undefined : rows;
      show(rows);
      return true;
    },
    async present() {
      if (!parts.length) {
        if (inline?.length) show(inline);
        return;
      }
      try {
        const bytes = new Uint8Array(parts.length * chunk);
        let offset = 0;
        for (const id of parts) {
          const part = await history.readFile(id);
          if (!part?.length || part.length > chunk ||
              (id !== parts.at(-1) && part.length !== chunk)) throw Error("archive part");
          bytes.set(part, offset);
          offset += part.length;
        }
        show(parse(decoder.decode(bytes.subarray(0, offset))));
      } catch {
        // The live ratchet and the original file remain usable.
        notify("chat:archiveDamaged");
      }
    },
  };
}
