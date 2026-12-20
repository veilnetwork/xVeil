import {scanIdentity, scanReply} from "./camera-fixture.js";
import jsQR from "jsqr";
import { PNG } from "pngjs";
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
  // Which artifacts the page actually FETCHED. Serving `application/wasm` and even
  // having main.dart.wasm on disk does not prove the page ran it: Flutter ships the
  // dart2js fallback beside it and picks at runtime. Until this was recorded, "built
  // with --wasm" was a claim about the build, not about what executed.
  const fetched = new Set();
  page.on("request", (r) => {
    const p = new URL(r.url()).pathname;
    if (p.endsWith(".wasm") || p.endsWith("main.dart.js")) fetched.add(p.split("/").pop());
  });
  // Headless Chrome on Linux reports synchronous GPU readback while
  // sampling camera frames. Keep every other warning and all errors fatal.
  const readback = /^\[\.WebGL-0x[\da-f]+\]GL Driver Message \(OpenGL, Performance, GL_CLOSE_PATH_NV, High\): GPU stall due to ReadPixels(?: \(this message will no longer repeat\))?$/i;
  page.on("console", (m) => {
    if (m.type() === "warning" && readback.test(m.text())) return;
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
  assert.ok(await page.evaluate(() => Promise.race([
    navigator.serviceWorker.ready.then(reg => !!reg.active),
    new Promise(resolve => setTimeout(() => resolve(false), 15000)),
  ])), "offline package did not activate");
  // The app module must have been fetched as wasm, and the dart2js bundle must NOT
  // have been. Asserting only that flutter-view appeared would pass on the fallback.
  assert.ok(
    fetched.has("main.dart.wasm"),
    "the page must execute the wasm app module, got: " + [...fetched].join(","),
  );
  assert.ok(
    !fetched.has("main.dart.js"),
    "the page fell back to dart2js: " + [...fetched].join(","),
  );
  // And it must be a real module in this engine, not merely requested.
  assert.equal(
    await page.evaluate(async () => {
      const r = await fetch("main.dart.wasm");
      return WebAssembly.validate(await r.arrayBuffer());
    }),
    true,
    "the served app module must validate as WebAssembly in this engine",
  );
  // Visible evidence of which artifacts executed, so the claim can be checked rather
  // than taken on trust. Blocking wasm outright is NOT a valid negative control here:
  // the app then fails to render and the run dies before these assertions.
  console.log("Executed artifacts: " + [...fetched].sort().join(", "));
  // Every @JS name the Dart app calls must actually exist in the PAGE, as a function.
  // A bundle that defines them only in the worker would leave the buttons throwing, and
  // grepping the bundle would not show which global scope they landed in.
  const interop = await page.evaluate(() => {
    const names = ["xveilLanguage", "saveVeilFile", "fetchVeilReference", "startVeil", "checkVeil", "connectVeil", "loginVeil", "publishVeil"];
    return Object.fromEntries(names.map((n) => [n, typeof globalThis[n]]));
  });
  for (const [name, kind] of Object.entries(interop)) {
    assert.equal(kind, "function", `page must expose ${name}, got ${kind}`);
  }
  console.log("Page interop: " + Object.keys(interop).join(", "));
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
  // Use real Flutter controls with empty relay subscriptions. The error
  // should be visible without having to scroll below the address inputs.
  let manualAttempts = 0;
  await page.routeWebSocket(/^wss:/, socket => {
    if (socket.url() === "wss://seed.example/ws") {
      if (++manualAttempts > 1) return socket.close();
      return socket.onMessage(() => {});
    }
    socket.onMessage(request => {
      const [type, id] = JSON.parse(request);
      if (type === "REQ") socket.send(JSON.stringify(["EOSE",id]));
    });
  });
  await page.locator("flt-semantics-placeholder").evaluate((e) => e.click());
  const choose = name => page.getByRole("button", {name}).evaluate(e => e.click());
  const language = async (label, option, code) => {
    // Flutter may append the active tooltip to the accessible button name.
    await choose(new RegExp("^" + label + "( |$)"));
    await page.getByRole("menuitem", {name:option, exact:true}).click();
    await page.waitForFunction(lang => document.documentElement.lang === lang, code);
    assert.equal(await page.evaluate(()=>localStorage.getItem("xveil.site.language")), code);
  };
  await language("Язык RU", "English", "en");
  await choose(/^Create identity/);
  await click("Create and sign in");
  await page.getByText(/Enter the same password/).first().waitFor({state:"attached"});
  await language("Language EN", "Русский", "ru");
  await page.getByText(/Введите одинаковый пароль/).first().waitFor({state:"attached"});
  await click("Назад");
  await language("Язык RU", "English", "en");
  await page.reload();
  await page.locator("flt-semantics-placeholder").evaluate(e=>e.click());
  await page.getByRole("button",{name:/^Link device/}).waitFor();
  await click("Network settings");
  await click("Check connection");
  await page.getByText(/No available node found/).first().waitFor();
  await language("Language EN", "Русский", "ru");
  await page.getByText(/Не удалось найти доступный узел/).first().waitFor();
  await click("К выбору личности");
  console.log("Language selection, validation, network errors and persistence passed");
  const home = await page.locator("body").innerText();
  assert.doesNotMatch(home, /testnet|wss:|ID узла|Адреса WSS|Имя сети/);
  assert.equal(await page.getByRole("textbox").count(), 0);
  await click("Чем отличается веб-версия");
  await page.getByText(/Скрытый том доступен только в приложении/).waitFor({state:"attached"});
  await click("Чем отличается веб-версия");
  await choose(/^Войти Откройте/);
  await enter("Тестовый пароль");
  await page.evaluate(() => {
    const login = window.loginVeil;
    window.loginVeil = (endpoint,pins,password,notify,network,key) => {
      window.loginAttempt = {endpoint,pins,network,key};
      window.loginVeil = login;
      setTimeout(() => notify("missing"), 100);
    };
  });
  await click("Войти с этой личностью");
  const attempt = await page.evaluate(() => window.loginAttempt);
  assert.equal(attempt.network,"production");
  assert.equal(attempt.key,"");
  assert.equal(attempt.endpoint,"");
  const pins = attempt.pins.split("\n");
  assert.equal(new Set(pins).size,3);
  assert.ok(pins.every(pin=>/^[a-f0-9]{64}$/.test(pin)));
  // The host chooses only the network and trusted identities. Simulate the
  // worker callback independently of the transport tests in chrome.js.
  await choose(/^Войти Откройте/);
  await enter("Тестовый пароль");
  await page.evaluate(() => {
    const login = window.loginVeil;
    window.loginVeil = (endpoint,pins,password,notify,network,key,identity) => {
      window.loginVeil = login;
      identity("1".repeat(64),"veil:bootstrap?pk=test",false);
      notify("online");
      notify("seed:"+"a".repeat(64));
      notify("route:private.example");
    };
  });
  await click("Войти с этой личностью");
  await page.getByRole("tab",{name:"Чаты"}).waitFor();
  assert.doesNotMatch(await page.locator("body").innerText(),/private\.example|wss:|ID узла/);
  await choose(/^Подготовить личность/);
  await page.getByRole("button",{name:"Опубликовать открытые ключи"}).waitFor();
  await page.getByRole("tab",{name:"Облако"}).click();
  await page.getByText(/Облако доступно после привязки/).waitFor();
  await page.getByRole("tab",{name:"Чаты"}).click();
  await page.getByRole("textbox",{name:"Приглашение или ID собеседника"}).waitFor();
  await click("Выйти");
  await click("Назад");
  console.log("Automatic sign-in, hidden routes, chat navigation and logout passed");
  await click("Настройки сети");
  await click("Проверить подключение");
  await page.getByText(/Не удалось найти доступный узел/).first().waitFor();
  await page.getByRole("switch",{name:/Своя сеть/}).evaluate(e=>e.click());
  await page.getByRole("textbox",{name:"Имя сети"}).waitFor({state:"attached"});
  await click("Проверить подключение");
  const problem = page.getByText("Нет подключения к сети Veil");
  await problem.waitFor();
  await page.getByText(/В этой сети не найдено действующих адресов/).waitFor();
  assert.ok((await problem.boundingBox()).y < 300);
  await enter("ID узла","a".repeat(64));
  await click("Подключиться");
  const stop = page.getByRole("button",{name:"Остановить и изменить настройки"});
  await stop.waitFor({timeout:10000});
  await page.getByRole("group",{name:/По указанным ID не найдено действующих адресов/}).waitFor();
  await stop.click();
  await page.getByRole("button",{name:"Подключиться",exact:true}).waitFor();
  await enter("Адреса WSS вручную","wss://seed.example/ws");
  const fallback = page.getByRole("checkbox",{name:/Искать запасной адрес/});
  await fallback.waitFor();
  assert.equal(await fallback.isChecked(),false);
  await click("Подключиться");
  await page.getByRole("group",{name:/Соединение WSS открылось, но узел не ответил/})
    .waitFor({timeout:13000});
  assert.equal(manualAttempts,1);
  await stop.click();
  await page.getByRole("button",{name:"Подключиться",exact:true}).waitFor();
  await page.context().setOffline(true);
  await page.waitForFunction(()=>navigator.onLine === false);
  await click("Подключиться");
  await page.getByRole("group",{name:/устройство не в сети/}).waitFor();
  await stop.click();
  await page.getByRole("button",{name:"Подключиться",exact:true}).waitFor();
  const stoppedAt = manualAttempts;
  await page.context().setOffline(false);
  await page.waitForFunction(()=>navigator.onLine === true);
  // Restoring focus after the disabled field is rebuilt can put the cursor
  // inside the host, where appending plain letters is still a valid address.
  const address = page.getByRole("textbox",{name:"Адреса WSS вручную",exact:true});
  await address.click();
  await page.waitForFunction(()=>document.activeElement?.value === "wss://seed.example/ws");
  await page.keyboard.insertText("#invalid");
  await page.waitForFunction(()=>document.activeElement?.value?.includes("#invalid"));
  await page.getByRole("button",{name:"Подключиться",exact:true}).click();
  // Flutter also mirrors live-region text in a transient screen reader announcement.
  await page.getByRole("group").getByText(/Проверьте имя сети, ключ точки встречи или адрес WSS/).waitFor();
  assert.equal(manualAttempts,stoppedAt);
  console.log("Offline state explained and stopped session stayed closed on network return");
  console.log("Empty relay subscriptions, silent WSS and invalid address explained, retries stopped, fallback off by default");
  await page.context().setOffline(true);
  await page.reload();
  await page.locator("flt-semantics-placeholder").evaluate((e) => e.click());
  assert.ok(await page.evaluate(async () => {
    const response = await fetch("./assets/NotoEmoji_400Regular.ttf");
    const font = await new FontFace("NotoEmoji", await response.arrayBuffer()).load();
    return response.ok && font.status === "loaded";
  }));
  await choose(/^Привязать устройство/);
  await scanIdentity(page, click);
  // Flutter clips semantic bounds at the viewport edge. A partly visible
  // label can accept focus without activating the underlying button.
  const prepare = page.getByRole("button", { name: "Получить код устройства", exact: true });
  await page.mouse.move(190, 480);
  await page.mouse.wheel(0, 360);
  await page.waitForFunction(
    button => button.getBoundingClientRect().bottom < innerHeight - 1,
    await prepare.elementHandle(),
  );
  await page.evaluate(() => {
    navigator.clipboard.writeText = async value => { window.copiedRequest = value; };
    const schedule = window.setTimeout;
    window.setTimeout = (fn, delay, ...args) => {
      if (delay === 1800000) {
        window.setTimeout = schedule;
        window.expirePair = fn;
      }
      return schedule(fn, delay, ...args);
    };
  });
  await prepare.click();
  await page
    .getByRole("button", { name: "Скопировать код устройства" })
    .waitFor({ state: "attached", timeout: 60000 });
  const qr = page.getByText("QR-код привязки браузера", {exact: true});
  await qr.waitFor({state: "attached"});
  await click("Скопировать код устройства");
  await page.waitForFunction(() => window.copiedRequest?.startsWith("veil:device?"));
  const request = await page.evaluate(() => window.copiedRequest);
  await page.waitForFunction(el => el.getBoundingClientRect().bottom <= innerHeight && el.getBoundingClientRect().height >= 250, await qr.elementHandle());
  const image = PNG.sync.read(await page.screenshot());
  assert.equal(jsQR(image.data, image.width, image.height)?.data, request);
  await scanReply(page, click);
  // Expiry while the scanner is still waiting must also release the camera.
  await page.evaluate(() => window.paintCode([[true]]));
  await click("Сканировать ответ");
  await page.waitForFunction(() => window.lastTrack.readyState === "live");
  await page.evaluate(() => window.expirePair());
  await page.waitForFunction(() =>
    !document.querySelector("dialog") && window.lastTrack.readyState === "ended");
  await qr.waitFor({state: "detached"});
  await page.getByText("Время ожидания истекло. Создайте новый код.", {exact:true}).first().waitFor({state:"attached"});
  await click("Получить код устройства");
  await qr.waitFor({state: "attached"});
  await click("Отмена");
  await qr.waitFor({state: "detached"});
  assert.equal(await page.evaluate(()=>globalThis.finishVeilPairing("","")),"expired");
  console.log("Offline pairing form and temporary key cancellation passed");
  await click("Назад");
  await choose(/^Создать личность/);
  await page
    .getByRole("button", { name: "Создать и войти" })
    .waitFor({ state: "attached" });
  // Capture the estimate the page itself asked for on entering this mode, before
  // anything is typed: wrapping it later would miss the call already made.
  await page.evaluate(() => {
    const estimate = globalThis.powEstimate;
    globalThis.powEstimate = (...a) =>
      estimate(...a).then((e) => {
        globalThis.powCost = e;
        return e;
      });
    const check = globalThis.profileCheck;
    globalThis.profileCheck = (...args) => {
      const result = check(...args);
      result.then((id) => (globalThis.created = id));
      return result;
    };
  });
  // The cost is stated BEFORE the person commits: one thread, minutes. Pin that
  // the warning is actually on screen, not merely present in the source.
  const warning = await page.evaluate(() => document.body.innerText);
  assert.match(warning, /одном потоке/);
  assert.match(warning, /в среднем/);
  await enter("Тестовый пароль");
  await enter("Повторите пароль");
  // The estimate is read from the module directly: the page asked for it when
  // this mode opened, before the test could wrap the call. Reading it here still
  // pins the number the warning is built from.
  const cost = await page.evaluate(() => globalThis.powEstimate());
  assert.equal(cost.bits, 24);
  assert.ok(cost.meanSeconds > 60, "the warning must not promise seconds");
  if (!process.argv.includes("--smoke")) {
    // Creation mines proof-of-work at the production target, which takes minutes
    // in one thread, so this waits on the result rather than a 15 s wall clock
    // that would abort a merely slow creation.
    await page.evaluate(() => {
      const login = window.loginVeil;
      window.loginVeil = (...args) => {
        window.autoLogin = args[0] === "" && args[2] === "pages-test-password" &&
          args[4] === "production" && args[1].split("\n").length === 3;
        return login(...args);
      };
    });
    await click("Создать и войти");
    await page.waitForFunction(() => !!globalThis.created, null, {
      timeout: 1_800_000,
    });
    await page.waitForFunction(()=>window.autoLogin === true);
    const id = await page.evaluate(() => globalThis.created);
    assert.match(id, /^[0-9a-f]{64}$/);
    assert.equal(
      await page.evaluate(() =>
        globalThis.profileCheck(false, "pages-test-password"),
      ),
      id,
    );
    console.log("Pages subdirectory, offline profile creation and unlock passed");
  }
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
