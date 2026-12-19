// Isolate the browser-to-edge path from Veil. Point a disposable Quick
// Tunnel at this process (directly or through an SSH reverse forward).
import { randomBytes } from "node:crypto";
import { once } from "node:events";
import { createServer } from "node:http";
import { chromium } from "playwright-core";
import { WebSocketServer } from "ws";

const url = process.env.XVEIL_TEST_WSS_URL;
const server = process.env.XVEIL_TEST_CONTROL_PROXY;
if (!/^wss:\/\/[a-z0-9-]{1,63}\.trycloudflare\.com\/ws$/.test(url))
  throw Error("Set XVEIL_TEST_WSS_URL to a temporary Quick Tunnel /ws address");
if (!/^(?:socks5|http):\/\/127\.0\.0\.1:\d{1,5}$/.test(server))
  throw Error("Set XVEIL_TEST_CONTROL_PROXY to a loopback proxy");

const tickets = new Map();
const site = createServer((_, res) => res.end("WSS test"));
const clients = [];
const wss = new WebSocketServer({
  host: "127.0.0.1",
  port: 8080,
  path: "/ws",
  maxPayload: 4096,
});
wss.on("connection", (ws) => {
  ws.on("error", () => ws.terminate());
  const stats = tickets.get(ws.protocol);
  if (!stats) return ws.terminate();
  tickets.delete(ws.protocol);
  const timeout = setTimeout(() => ws.terminate(), 30000);
  ws.once("close", () => clearTimeout(timeout));
  ws.on("message", (data, binary) => {
    if (
      !binary ||
      data.length !== stats.size ||
      stats.atOrigin + data.length > 65536
    )
      return ws.terminate();
    stats.atOrigin += data.length;
    ws.send(data);
  });
});

async function measure(page, size) {
  const key = randomBytes(32).toString("hex");
  const stats = { size, atOrigin: 0 };
  tickets.set(key, stats);
  try {
    const result = await page.evaluate(
      ([url, key, size]) =>
        new Promise((resolve) => {
          const ws = new WebSocket(url, key);
          ws.binaryType = "arraybuffer";
          let received = 0,
            opened = false;
          const bytes = new Uint8Array(size);
          const send = () => ws.send(crypto.getRandomValues(bytes));
          const timeout = setTimeout(() => finish("timeout"), 30000);
          function finish(reason) {
            clearTimeout(timeout);
            ws.onclose = ws.onmessage = ws.onopen = null;
            ws.close();
            resolve({ opened, received, reason });
          }
          ws.onopen = () => {
            opened = true;
            send();
          };
          ws.onclose = () => finish("closed");
          ws.onmessage = (e) => {
            if (
              !(e.data instanceof ArrayBuffer) ||
              e.data.byteLength !== size ||
              new Uint8Array(e.data).some((b, i) => b !== bytes[i])
            )
              return finish("mismatch");
            received += size;
            if (received === 65536) return finish("complete");
            send();
          };
        }),
      [url, key, size],
    );
    return { ...stats, ...result };
  } finally {
    tickets.delete(key);
  }
}

try {
  await once(wss, "listening");
  site.listen(0, "127.0.0.1");
  await once(site, "listening");
  const pages = [];
  for (const proxy of [undefined, { server, bypass: "127.0.0.1,localhost" }]) {
    const browser = await chromium.launch({
      channel: "chrome",
      headless: true,
      proxy,
    });
    clients.push(browser);
    const page = await browser.newPage();
    await page.goto("http://127.0.0.1:" + site.address().port);
    pages.push(page);
  }
  for (const size of [1024, 2048, 4096]) {
    const [direct, control] = await Promise.all(
      pages.map((page) => measure(page, size)),
    );
    console.log(JSON.stringify({ direct, control }));
    if (direct.reason !== "complete" || control.reason !== "complete")
      process.exitCode = 1;
  }
} finally {
  await Promise.all(clients.map((browser) => browser.close()));
  for (const ws of wss.clients) ws.terminate();
  wss.close();
  site.close();
}
