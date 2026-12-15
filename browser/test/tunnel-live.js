import { spawn } from "node:child_process";
import { mkdtempSync, existsSync, readFileSync, rmSync } from "node:fs";
import { once } from "node:events";
import { tmpdir } from "node:os";
import { setTimeout as delay } from "node:timers/promises";
import { WebSocketServer } from "ws";
import { chromium } from "playwright-core";
import { createServer } from "node:http";
import assert from "node:assert/strict";

const wss = new WebSocketServer({
  host: "127.0.0.1",
  port: 8080,
  path: "/ws",
  maxPayload: 4096,
});
await once(wss, "listening");
wss.on("connection", (ws) => {
  ws.on("error", () => ws.terminate());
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
const child = spawn(process.execPath, ["src/tunnel.js"], {
  env: { ...process.env, HOME: tmp, VEIL_WSS_ENDPOINT_FILE: file },
  stdio: "inherit",
});
let browser;
try {
  for (let i = 0; i < 210 && !existsSync(file) && child.exitCode === null; i++)
    await delay(1000);
  assert.ok(existsSync(file), "no verified Quick Tunnel");
  const url = readFileSync(file, "utf8");
  browser = await chromium.launch({ channel: "chrome", headless: true });
  const page = await browser.newPage();
  await page.goto("http://127.0.0.1:" + site.address().port);
  assert.equal(
    await page.evaluate((url) => globalThis.checkVeil("testnet", "", url), url),
    new URL(url).host,
  );
  console.log("Chrome passed a HELLO through Quick Tunnel");
} finally {
  if (child.exitCode === null) {
    child.kill();
    await once(child, "exit");
  }
  await browser?.close();
  site.close();
  for (const ws of wss.clients) ws.terminate();
  wss.close();
  assert.ok(!existsSync(file));
  rmSync(tmp, { recursive: true });
}
