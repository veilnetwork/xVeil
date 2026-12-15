import { label, newest, query } from "./discovery.js";

const relays = [
  "wss://relay.damus.io",
  "wss://nos.lol",
  "wss://relay.primal.net",
];
let protocol;
async function open(url) {
  protocol ??= import("./protocol/veil.js").then(async (module) => {
    await module.default();
    return module;
  });
  const { hello, check_hello } = await protocol;
  const request = hello();
  return new Promise((resolve) => {
    const ws = new WebSocket(url);
    const timer = setTimeout(() => finish(false), 5000);
    function finish(ok) {
      clearTimeout(timer);
      ws.onmessage = ws.onopen = ws.onerror = ws.onclose = null;
      ws.close();
      resolve(ok);
    }
    ws.binaryType = "arraybuffer";
    ws.onopen = () => ws.send(request);
    const buffer = new Uint8Array(65560);
    let used = 0;
    ws.onmessage = ({ data }) => {
      if (
        !(data instanceof ArrayBuffer) ||
        !data.byteLength ||
        data.byteLength > buffer.length - used
      )
        return finish(false);
      buffer.set(new Uint8Array(data), used);
      used += data.byteLength;
      if (used < 24) return;
      const result = check_hello(buffer.subarray(0, used));
      if (result !== 0) finish(result === 1);
    };
    ws.onerror = ws.onclose = () => finish(false);
  });
}

globalThis.checkVeil = async (name, key, manual) => {
  if (manual) {
    let url;
    try {
      url = new URL(manual);
    } catch {
      return "invalid";
    }
    if (
      url.protocol !== "wss:" ||
      url.username ||
      url.password ||
      url.search ||
      url.hash ||
      url.pathname !== "/ws"
    )
      return "invalid";
    return (await open(url.href)) ? url.host : "offline";
  }
  let d;
  try {
    d = label(name, key);
  } catch {
    return "invalid";
  }
  const cacheKey = "veil." + d;
  let cache = [];
  try {
    const stored = JSON.parse(sessionStorage.getItem(cacheKey));
    if (Array.isArray(stored)) cache = newest(stored.slice(0, 16), d);
  } catch {}
  if (cache.length && (await open(cache[0].content)))
    return new URL(cache[0].content).host;
  const replies = await Promise.allSettled(relays.map((r) => query(r, d)));
  const records = newest(
    [...replies.flatMap((r) => r.value ?? []), ...cache],
    d,
  );
  try {
    sessionStorage.setItem(cacheKey, JSON.stringify(records));
  } catch {}
  const urls = [...new Set(records.map((e) => e.content))].slice(0, 4);
  if (!urls.length) return "empty";
  try {
    return await Promise.any(
      urls.map(async (url) => {
        if (!(await open(url))) throw Error();
        return new URL(url).host;
      }),
    );
  } catch {
    return "offline";
  }
};

// No key handles survive this local round-trip check.
globalThis.profileCheck = (create, password) =>
  new Promise((resolve) => {
    const worker = new Worker("./profile-worker.js", { type: "module" });
    const timer = setTimeout(() => finish("storage"), 30000);
    function finish(result) {
      clearTimeout(timer);
      worker.terminate();
      resolve(result);
    }
    worker.onerror = () => finish("storage");
    worker.onmessage = ({ data }) => finish(data);
    worker.postMessage({ create, password });
  });
