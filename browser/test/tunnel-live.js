import { spawn } from "node:child_process";
import { probe, supervise } from "../src/tunnel.js";
import { resolve4, resolve6, resolveNs, Resolver } from "node:dns/promises";
import { mkdtempSync, existsSync, readFileSync, rmSync } from "node:fs";
import { once } from "node:events";
import { tmpdir } from "node:os";
import { setTimeout as delay } from "node:timers/promises";
import WebSocket, { WebSocketServer } from "ws";
import { randomBytes } from "node:crypto";
import { chromium } from "playwright-core";
import { createServer } from "node:http";
import assert from "node:assert/strict";

const native = process.argv.includes("--native");
const pin = process.env.VEIL_TEST_PIN;
if (native) assert.match(pin, /^[a-f0-9]{64}$/);
let ticket;
const wss = new WebSocketServer({
  host: "127.0.0.1",
  port: 8080,
  path: "/ws",
  maxPayload: native ? 65536 : 4096,
});
await once(wss, "listening");
wss.on("connection", (ws, req) => {
  ws.on("error", () => ws.terminate());
  if (native) {
    // Each attempt admits one test connection with a fresh subprotocol
    // ticket. Only an authenticated response passes the native probe.
    if (!ticket || ws.protocol !== ticket) {
      if (ws.protocol) console.warn("Unexpected test subprotocol");
      return ws.close();
    }
    ticket = undefined;
    const origin = req.headers.origin;
    console.log("Origin received", origin === "http://127.0.0.1:" + site.address().port
      ? "page origin" : origin === "*" ? "wildcard" : origin ? "other" : "missing");
    const start = Date.now();
    let sent = 0, received = 0;
    const node = new WebSocket("ws://127.0.0.1:18088/ws", {
      handshakeTimeout: 3000,
      maxPayload: 65536,
    });
    const deadline = setTimeout(() => ws.terminate(), 12000);
    ws.on("close", code => {
      console.log("Test socket closed", {code, sent, received, ms: Date.now()-start});
      clearTimeout(deadline);
      node.terminate();
    });
    node.on("error", () => ws.terminate());
    node.on("close", () => ws.close());
    ws.pause();
    node.once("open", () => ws.resume());
    node.on("message", data => {
      received++;
      ws.send(data);
    });
    ws.on("message", data => {
      sent++;
      if (node.readyState === WebSocket.OPEN) node.send(data);
      else ws.terminate();
    });
    return;
  }
  ws.once("message", (data) => {
    if (data.length < 2072 || data.toString("ascii", 0, 4) !== "OVL1")
      return ws.terminate();
    const response = Buffer.from(data);
    response.fill(5, 26, 58);
    ws.send(response);
  });
});
const site = createServer((req, res) => {
  const path = req.url;
  if (
    !["/discovery.js", "/protocol/veil.js", "/protocol/veil_bg.wasm"].includes(
      path,
    )
  )
    return res
      .writeHead(200, { "Content-Type": "text/html" })
      .end('<script src="/discovery.js"></script>');
  res
    .writeHead(200, {
      "Content-Type": path.endsWith(".wasm")
        ? "application/wasm"
        : "application/javascript",
    })
    .end(readFileSync("build/web" + path));
});
site.listen(0, "127.0.0.1");
await once(site, "listening");
const tmp = mkdtempSync(tmpdir() + "/veil-tunnel-");
const file = tmp + "/endpoint";
// Compare the local resolver with an authoritative server for the
// assigned host. No addresses from these diagnostics enter discovery.
async function diagnose(url) {
  const name = new URL(url).hostname;
  const report = async (label, lookup) => {
    try {
      console.log(label, (await lookup()).length, "records");
    } catch (e) {
      console.log(label, e.code);
    }
  };
  await Promise.all([
    report("DNS A", () => resolve4(name)),
    report("DNS AAAA", () => resolve6(name)),
    report("Authoritative A", async () => {
      const [ns] = await resolveNs("trycloudflare.com");
      const resolver = new Resolver({ timeout: 3000, tries: 1 });
      resolver.setServers(await resolve4(ns));
      return resolver.resolve4(name);
    }),
  ]);
}
let child, browser, page;
async function chromeProbe(url) {
  ticket = randomBytes(32).toString("hex");
  try {
    const result = await page.evaluate(async ([url, pin, ticket]) => {
      const Socket = globalThis.WebSocket;
      const start = performance.now();
      const elapsed = () => Math.round(performance.now()-start);
      const stats = {opened:null, sent:0, received:0};
      globalThis.WebSocket = class extends Socket {
        constructor(address) {
          if (address !== url) throw Error("unexpected socket");
          super(address, ticket);
          this.addEventListener("open", () => {stats.opened=elapsed();});
          this.addEventListener("message", () => {stats.received++;});
        }
        send(data) {
          stats.sent++;
          return super.send(data);
        }
      };
      try {
        const result = await globalThis.checkVeil("testnet", "", url, pin);
        return {result,...stats,ms:elapsed()};
      } finally {
        globalThis.WebSocket = Socket;
      }
    }, [url, pin, ticket]);
    console.log("Native probe", {admitted: !ticket, ...result});
    return result.result === "verified" && !ticket;
  } finally {
    ticket = undefined;
  }
}
const stop = supervise(file, {
  start: (cmd, args, opts) => {
    child = spawn(cmd, args, { ...opts, env: { ...process.env, HOME: tmp } });
    child.stderr.on("data", chunk => {
      // Avoid recording the temporary public hostname or tunnel credentials.
      const category = chunk.toString().match(/timeout|deadline exceeded|connection reset|stream error|no such host|failed to dial|context canceled|connection refused|connection terminated|EOF/i);
      if (category) console.warn("Tunnel diagnostic", category[0]);
      for (const match of chunk.toString().matchAll(/protocol=(quic|http2)\b/g))
        console.log("Tunnel transport", match[1]);
    });
    return child;
  },
  verify: async (url) => {
    const verified = native ? page && await chromeProbe(url) : await probe(url);
    if (!verified) await diagnose(url);
    return verified;
  },
});
try {
  const server = process.env.XVEIL_TEST_CHROME_PROXY;
  browser = await chromium.launch({
    channel: "chrome",
    headless: true,
    proxy: server ? {server, bypass: "127.0.0.1,localhost"} : undefined,
  });
  page = await browser.newPage();
  const cdp = await page.context().newCDPSession(page);
  await cdp.send("Network.enable");
  cdp.on("Network.webSocketHandshakeResponseReceived", ({response}) => {
    const allow = Object.entries(response.headers).find(([key]) =>
      key.toLowerCase() === "access-control-allow-origin")?.[1];
    console.log("Access-Control-Allow-Origin", allow === "*" ? "wildcard" :
      allow === undefined ? "absent" : "specific");
    const ray = Object.entries(response.headers).find(([key]) => key.toLowerCase() === "cf-ray")?.[1];
    const colo = /-([A-Z]{3})$/.exec(ray)?.[1];
    console.log("WebSocket upgrade", response.status, colo ?? "unknown edge");
  });
  await page.goto("http://127.0.0.1:" + site.address().port);
  if (native) {
    page.on("console", msg => {
      const code = msg.text().match(/ERR_[A-Z_]+|Unexpected response code: \d+/);
      if (code) console.warn("Chrome WSS", code[0]);
    });
  }
  for (let i = 0; i < 350 && !existsSync(file) && child.exitCode === null && child.signalCode === null; i++)
    await delay(1000);
  assert.ok(existsSync(file), "no verified Quick Tunnel");
  const url = readFileSync(file, "utf8");
  if (native) {
    console.log("Chrome verified the native node and encrypted keepalive through Quick Tunnel");
  } else {
    assert.equal(
      await page.evaluate((url) => globalThis.checkVeil("testnet", "", url), url),
      new URL(url).host,
    );
    console.log("Chrome passed a HELLO through Quick Tunnel");
  }
} finally {
  if (child.exitCode === null && child.signalCode === null) {
    stop();
    await once(child, "exit");
  }
  await browser?.close();
  site.close();
  for (const ws of wss.clients) ws.terminate();
  wss.close();
  assert.ok(!existsSync(file));
  rmSync(tmp, { recursive: true });
}
