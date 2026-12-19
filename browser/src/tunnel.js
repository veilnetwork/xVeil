// Run under the same service manager as Veil, with Restart=always.
import { spawn } from "node:child_process";
import { writeFileSync, renameSync, rmSync } from "node:fs";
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

export function probe(url) {
  return new Promise((resolve) => {
    const ws = new WebSocket(url, {
      handshakeTimeout: 8000,
      maxPayload: 65536,
    });
    ws.on("error", (err) => {
      const status = /^Unexpected server response: (\d{3})$/.exec(err.message);
      console.warn("Tunnel probe failed", err.code || status?.[1] || "upgrade");
      resolve(false);
    });
    ws.once("open", () => {
      ws.terminate();
      resolve(true);
    });
    ws.once("close", () => resolve(false));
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
    let ok = false;
    try {
      ok = target && (await verify(target));
    } catch {
      console.warn("Tunnel verification failed");
    } finally {
      probing = false;
    }
    if (stopped || target !== url) return;
    if (!ok) {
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
if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href)
  supervise(process.env.VEIL_WSS_ENDPOINT_FILE);
