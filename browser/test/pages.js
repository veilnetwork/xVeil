import { chromium } from "playwright-core";
import { createServer } from "node:http";
import { readFileSync } from "node:fs";
import { once } from "node:events";
import assert from "node:assert/strict";

const prefix = "/xVeil/app/";
const site = createServer((req, res) => {
  const path = new URL(req.url, "http://localhost").pathname;
  if (!path.startsWith(prefix)) return res.writeHead(404).end();
  const file = path.slice(prefix.length) || "index.html";
  const type = {
    js: "text/javascript",
    mjs: "text/javascript",
    wasm: "application/wasm",
    html: "text/html",
    css: "text/css",
    webmanifest: "application/manifest+json",
  }[file.split(".").pop()];
  try {
    const bytes = readFileSync((process.env.XVEIL_WEB_ROOT || "build/web") + "/" + file);
    res
      .writeHead(200, { "Content-Type": type || "application/octet-stream" })
      .end(bytes);
  } catch {
    res.writeHead(404).end();
  }
});
const browser = await chromium.launch({ channel: "chrome", headless: true });
try {
  site.listen(0, "127.0.0.1");
  await once(site, "listening");
  const url = "http://127.0.0.1:" + site.address().port + prefix;
  const page = await browser.newPage({ viewport: { width: 390, height: 844 } });
  const failures = [];
  page.on("console", (m) => {
    if (m.type() === "error" || m.type() === "warning")
      failures.push(m.text().slice(0, 200));
  });
  page.on("pageerror", (e) => failures.push(e.message));
  await page.context().route("**/*", (route) => {
    const target = route.request().url();
    if (target.startsWith(url)) return route.continue();
    failures.push(target);
    return route.abort();
  });
  page.setDefaultTimeout(5000);
  await page.goto(url);
  await page.waitForSelector("flutter-view", {
    state: "attached",
    timeout: 15000,
  });
  await page.waitForFunction(
    async () => !!(await navigator.serviceWorker.getRegistration())?.active,
  );
  assert.equal(
    await page.evaluate(
      async () => (await navigator.serviceWorker.ready).scope,
    ),
    url,
  );
  const click = (name) =>
    page.getByRole("button", { name, exact: true }).evaluate((e) => e.click());
  const enter = async (name,value="pages-test-password") => {
    const field = page.getByRole("textbox", { name, exact: true });
    await field.evaluate((e) => e.focus());
    await page.evaluate(
      () =>
        new Promise((resolve) =>
          requestAnimationFrame(() => requestAnimationFrame(() => resolve())),
        ),
    );
    await page.keyboard.type(value, { delay: 25 });
  };
  await page.context().setOffline(true);
  await page.reload();
  await page.locator("flt-semantics-placeholder").evaluate((e) => e.click());
  assert.ok(await page.evaluate(async () => {
    const response = await fetch("./assets/NotoEmoji_400Regular.ttf");
    const font = await new FontFace("NotoEmoji", await response.arrayBuffer()).load();
    return response.ok && font.status === "loaded";
  }));
  await click("Локальный ключ личности");
  await click("Привязать");
  await enter("Приглашение или ID своей личности","a".repeat(64));
  await click("Получить код устройства");
  await page.getByRole("button",{name:"Скопировать код устройства"}).waitFor({state:"attached"});
  await click("Отмена");
  assert.equal(await page.evaluate(()=>globalThis.finishVeilPairing("","")),"expired");
  console.log("Offline pairing form and temporary key cancellation passed");
  await click("Создать");
  await page
    .getByRole("button", { name: "Создать ключ" })
    .waitFor({ state: "attached" });
  await enter("Тестовый пароль");
  await enter("Повторите пароль");
  // Wait for the worker result itself. Opening IndexedDB from the test
  // during initial setup races creation of the vault in the worker.
  await page.evaluate(() => {
    const check = globalThis.profileCheck;
    globalThis.profileCheck = (...args) => {
      const result = check(...args);
      result.then((id) => (globalThis.created = id));
      return result;
    };
  });
  await click("Создать ключ");
  await page.waitForFunction(() => !!globalThis.created, null, {
    timeout: 15000,
  });
  const id = await page.evaluate(() => globalThis.created);
  assert.match(id, /^[0-9a-f]{64}$/);
  assert.equal(
    await page.evaluate(() =>
      globalThis.profileCheck(false, "pages-test-password"),
    ),
    id,
  );
  console.log("Pages subdirectory, offline profile creation and unlock passed");
  const sample = Buffer.from([0,1,127,128,255]);
  const chooser = page.waitForEvent("filechooser");
  const picked = page.evaluate(() => globalThis.pickVeilFile());
  await (await chooser).setFiles({
    name: "test.bin", mimeType: "application/octet-stream", buffer: sample,
  });
  const file = JSON.parse(await picked);
  assert.equal(file.name, "test.bin");
  assert.deepEqual(Buffer.from(file.data,"base64"), sample);
  const download = page.waitForEvent("download");
  await page.evaluate(({name,data})=>globalThis.saveVeilFile(name,data),file);
  const received = await download;
  assert.equal(received.suggestedFilename(),file.name);
  assert.deepEqual(readFileSync(await received.path()),sample);
  console.log("Offline attachment picker and download passed");
  assert.deepEqual(failures, []);
} finally {
  await browser.close();
  site.close();
}
