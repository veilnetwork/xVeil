// Run under the same service manager as Veil, with Restart=always.
import { spawn } from "node:child_process";
import { readFileSync, writeFileSync, renameSync, rmSync } from "node:fs";
import { isAbsolute } from "node:path";
import { pathToFileURL } from "node:url";
import WebSocket from "ws";

export function endpoint(line) {
  const match =
    /(?:^|\s)https:\/\/([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.trycloudflare\.com)\/?(?=\s|$)/.exec(
      line,
    );
  return match && "wss://" + match[1] + "/ws";
}

let wasm;
function protocol() {
  return wasm ??= import("../web/protocol/veil.js").then(api => {
    api.initSync({module: readFileSync(new URL("../web/protocol/veil_bg.wasm", import.meta.url))});
    return api;
  });
}

export async function nodeVerifier(pin) {
  if (!/^[0-9a-f]{64}$/.test(pin)) throw Error("Invalid VEIL_WSS_NODE_ID");
  const { Probe } = await protocol();
  return url => checkSocket(url, () => new Probe(pin));
}

// An HTTP upgrade can succeed while the tunnel drops all binary frames.
// Without a configured pin, require at least a non-echo Veil HELLO.
export async function probe(url) {
  const { hello, check_hello_reply } = await protocol();
  return checkSocket(url, () => {
    const request = hello();
    const buffer = Buffer.alloc(65536 + 24);
    let used = 0, confirmed = false;
    return {
      start: () => request,
      receive(chunk) {
        if (!chunk.length || chunk.length > buffer.length - used) throw Error("HELLO size");
        buffer.set(chunk, used);
        used += chunk.length;
        const status = check_hello_reply(buffer.subarray(0, used), request);
        if (status < 0) throw Error("invalid HELLO");
        confirmed = status === 1;
        return [];
      },
      confirmed: () => confirmed,
      free() {},
    };
  });
}

// Chrome hides the response body of a refused WebSocket upgrade. The
// supervisor can extract the provider's 1xxx code without logging the body.
function rejectedUpgrade(response, finish) {
  const status = String(response.statusCode);
  if (status !== "530") {
    finish(false, status);
    response.destroy();
    return;
  }
  const limit = 16384;
  let body = "",
    done = false;
  const timer = setTimeout(close, 1000);
  function close() {
    if (done) return;
    done = true;
    clearTimeout(timer);
    const code =
      /\berror code:\s*(1\d{3})\b/i.exec(body)?.[1] ??
      /data-translate="error">Error<\/span>\s*<span[^>]{0,100}>\s*(1\d{3})\b/i.exec(
        body,
      )?.[1];
    finish(false, code ? status + " (Cloudflare " + code + ")" : status);
    response.destroy();
  }
  response.on("data", (chunk) => {
    body += chunk.toString("latin1", 0, limit - body.length);
    if (body.length >= limit) close();
  });
  response.once("end", close);
  response.once("close", close);
  response.once("error", close);
}

function checkSocket(url, session) {
  return new Promise((resolve) => {
    const ws = new WebSocket(url, {
      handshakeTimeout: 8000,
      maxPayload: 65536,
    });
    let peer, deadline, finished = false, received = false;
    function finish(ok, reason) {
      if (finished) return;
      finished = true;
      if (!ok) console.warn("Tunnel probe failed", reason);
      clearTimeout(deadline);
      peer?.free();
      peer = undefined;
      resolve(ok);
      if (ws.readyState === WebSocket.OPEN) ws.terminate();
    }
    ws.once("unexpected-response", (_,response) => rejectedUpgrade(response,finish));
    ws.on("error", (err) => {
      const status = /^Unexpected server response: (\d{3})$/.exec(err.message);
      finish(false, err.code || status?.[1] || "socket");
    });
    ws.once("open", () => {
      try {
        peer = session();
        deadline = setTimeout(() => finish(false, received ? "incomplete Veil handshake" : "no Veil reply"), 8000);
        ws.send(peer.start());
      } catch {
        finish(false, "HELLO send");
      }
    });
    ws.on("message", (chunk, binary) => {
      if (!binary || !peer) return finish(false, "unexpected frame");
      received = true;
      try {
        const reply = peer.receive(chunk, BigInt(Math.floor(Date.now()/1000)));
        if (reply.length) ws.send(reply);
        if (peer.confirmed()) finish(true);
      } catch {
        finish(false, "invalid Veil reply");
      }
    });
    ws.once("close", () => finish(false, "early close"));
  });
}

export function supervise(
  file,
  {
    start = spawn,
    verify = probe,
    interval = 20000,
    initialDelay = 12000,
  } = {},
) {
  if (!file || !isAbsolute(file))
    throw Error("Set VEIL_WSS_ENDPOINT_FILE to a private absolute path");
  const clear = () => rmSync(file, { force: true });
  clear();
  const child = start(
    "cloudflared",
    ["tunnel", "--no-autoupdate", "--url", "http://127.0.0.1:8080"],
    { stdio: ["ignore", "pipe", "pipe"] },
  );
  let firstCheck,
    url,
    generation = 0,
    published = false,
    stopped = false,
    probing = false,
    reached = false,
    failures = 0;
  function stop() {
    if (stopped) return;
    stopped = true;
    clearInterval(timer);
    clearTimeout(firstCheck);
    clear();
    child.kill("SIGTERM");
  }
  async function check() {
    if (probing || stopped || firstCheck) return;
    probing = true;
    const target = url;
    const attempt = generation;
    let ok = false;
    try {
      ok = target && (await verify(target));
      // One connection can succeed while the next stalls at the edge.
      // Confirm a new lease on a fresh socket, including after withdrawal.
      if (ok && !published && !stopped && attempt === generation)
        ok = await verify(target);
    } catch {
      console.warn("Tunnel verification failed");
    } finally {
      probing = false;
    }
    if (stopped || attempt !== generation) return;
    if (!ok) {
      published = false;
      clear();
      // Initial DNS propagation plus a cached negative answer can consume
      // the entire ordinary retry budget. Never advertise while waiting.
      if (++failures >= (reached ? 10 : 16)) stop();
      return;
    }
    reached = true;
    failures = 0;
    const tmp = file + "." + process.pid;
    writeFileSync(tmp, target, { mode: 0o600, flag: "wx" });
    renameSync(tmp, file);
    published = true;
  }
  const timer = setInterval(check, interval);
  for (const stream of [child.stderr, child.stdout]) {
    let line = "";
    stream.setEncoding("utf8");
    stream.on("data", (data) => {
      const parts = (line + data).split(/[\r\n]/);
      line = parts.pop().slice(-2048);
      for (const part of parts) {
        const next = endpoint(part);
        if (/ ERR /.test(part)) console.warn("cloudflared reported an error");
        if (next && next !== url && !stopped) {
          console.info("Quick Tunnel assigned, waiting for DNS");
          clear();
          url = next;
          generation++;
          published = false;
          reached = false;
          failures = 0;
          clearTimeout(firstCheck);
          firstCheck = setTimeout(() => {
            firstCheck = undefined;
            void check();
          }, initialDelay);
        }
      }
    });
  }
  function exited() {
    process.off("SIGINT", stop);
    process.off("SIGTERM", stop);
    if (!stopped) process.exitCode = 1;
    stop();
  }
  child.once("error", exited);
  child.once("exit", exited);
  process.once("SIGINT", stop);
  process.once("SIGTERM", stop);
  return stop;
}
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const file = process.env.VEIL_WSS_ENDPOINT_FILE;
  const pin = process.env.VEIL_WSS_NODE_ID;
  if (file && isAbsolute(file)) rmSync(file, {force:true});
  if (pin === undefined) await protocol();
  supervise(file, {verify: pin === undefined ? probe : await nodeVerifier(pin)});
}
