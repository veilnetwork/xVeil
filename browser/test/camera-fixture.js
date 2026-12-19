import { execFileSync } from "node:child_process";
import qrCode from "qrcode-generator";
import assert from "node:assert/strict";
import { contactId } from "../src/invite.js";

const invite = "veil:bootstrap?pk=" + Buffer.alloc(32,251).toString("base64") + "&a=ed25519&nc=";
function matrix(text) {
  const qr = qrCode(0,"L");
  qr.addData(text, "Byte");
  qr.make();
  const indexes = Array.from({length:qr.getModuleCount()}, (_,i) => i);
  return indexes.map(i => indexes.map(j => qr.isDark(i,j)));
}

// A real video track with synthetic frames. No physical camera permissions.
async function installCamera(page, text) {
  await page.evaluate(rows => {
    window.paintCode = rows => {
      const canvas = document.createElement("canvas");
      canvas.width = canvas.height = (rows.length + 8) * 7;
      const ctx = canvas.getContext("2d");
      ctx.fillStyle = "#fff";
      ctx.fillRect(0,0,canvas.width,canvas.height);
      ctx.fillStyle = "#000";
      rows.forEach((row,i) => row.forEach((dark,j) => {
        if (dark) ctx.fillRect((j+4)*7,(i+4)*7,7,7);
      }));
      window.fakeCamera = canvas;
    };
    window.paintCode(rows);
    navigator.mediaDevices.getUserMedia = async options => {
      if (options.audio !== false || !options.video) throw Error("Unexpected media request");
      const canvas = window.liveCanvas = window.fakeCamera;
      const stream = canvas.captureStream(10);
      // A static canvas may send its only frame before video.srcObject is set.
      const id = setInterval(() => {
        if (stream.active) canvas.getContext("2d").fillRect(0,0,1,1);
        else clearInterval(id);
      }, 120);
      window.lastTrack = stream.getVideoTracks()[0];
      if (window.delayPermission) await new Promise(resolve => {window.allowCamera = resolve;});
      return stream;
    };
  }, matrix(text));
}

export function nativeFrames(text) {
  return JSON.parse(execFileSync("dart", [
    "--packages=.dart_tool/package_config.json", "tool/link_frames.dart"
  ], {input:text, encoding:"utf8", cwd:new URL("..", import.meta.url)}));
}

export async function scanNativeReply(page, text) {
  const frames = text.length > 480 ? nativeFrames(text) : [text];
  assert.ok(frames.length > 0);
  await installCamera(page, frames[0]);
  if (frames.length > 1) {
    await page.evaluate(images => {
      // Start on the first frame and repeat, just like scanning mid-cycle.
      const id = setInterval(() => {
        if (!window.lastTrack?.readyState) return;
        if (!window.lastTrack.enabled || window.lastTrack.readyState === "ended") {
          clearInterval(id);
          return;
        }
        const rows = images.shift();
        images.push(rows);
        window.paintCode(rows);
        const live = window.liveCanvas;
        live.getContext("2d").drawImage(window.fakeCamera,0,0,live.width,live.height);
      }, 650);
    }, frames.map(matrix));
  }
  const scanned = await page.evaluate(() => window.scanVeilPairing(true));
  assert.ok(scanned === text, "Native link reply changed or rejected during QR scan");
  assert.equal(await page.evaluate(() => window.lastTrack.readyState), "ended");
  console.log("Read native device grant from camera track, QR frames:",frames.length);
  return scanned;
}

export async function scanIdentity(page, click) {
  await installCamera(page, invite);
  await page.evaluate(() => {
    const scan = window.scanVeilPairing;
    window.scanVeilPairing = async reply => {
      const result = await scan(reply);
      window.lastScan = result;
      return result;
    };
    window.delayPermission = true;
  });
  await page.evaluate(() => {
    window.simulateCamera = navigator.mediaDevices.getUserMedia;
    navigator.mediaDevices.getUserMedia = async () => { throw new DOMException("Denied","NotAllowedError"); };
  });
  await click("Сканировать QR-код личности");
  await page.getByText("Нет доступа к камере. Разрешите его или вставьте код вручную.", {exact:true})
    .first().waitFor({state:"attached"});
  await page.evaluate(() => {navigator.mediaDevices.getUserMedia = window.simulateCamera;});
  await click("Сканировать QR-код личности");
  await page.waitForFunction(() => window.allowCamera);
  await page.getByRole("button",{name:"Закрыть камеру"}).click();
  await page.evaluate(() => {window.delayPermission = false; window.allowCamera();});
  await page.waitForFunction(() => window.lastTrack.readyState === "ended");
  await page.waitForFunction(el => el.getAttribute("aria-disabled") !== "true",
    await page.getByRole("button",{name:"Сканировать QR-код личности"}).elementHandle());
  await page.evaluate(() => { window.lastScan = undefined; });
  await click("Сканировать QR-код личности");
  await page.waitForFunction(() => window.lastScan !== undefined);
  assert.equal(await page.evaluate(() => window.lastScan), invite);
  await page.waitForFunction(() => !document.querySelector("dialog") && window.lastTrack.readyState === "ended");
}

export async function scanReply(page, click) {
  const makeReply = src => "veil:xveil-device?" + new URLSearchParams({
    v:"1", gid:"a".repeat(64), src, invite, mh:"A".repeat(43),
    exp:String(Date.now()+600000), doc:"AQI",
  });
  const reply = makeReply(contactId(invite));
  await page.evaluate(rows => window.paintCode(rows), matrix(makeReply("b".repeat(64))));
  await click("Сканировать ответ");
  await page.locator("dialog [role=status]").filter({hasText:"выбранной личности"}).waitFor();
  assert.equal(await page.evaluate(() => window.lastTrack.readyState),"live");
  await page.getByRole("button",{name:"Закрыть камеру"}).click();
  await page.waitForFunction(() => window.lastTrack.readyState === "ended");
  await page.evaluate(rows => window.paintCode(rows), matrix(reply));
  await page.getByRole("button",{name:"Сканировать ответ"}).waitFor({state:"attached"});
  await page.evaluate(() => { window.lastScan = undefined; });
  await click("Сканировать ответ");
  await page.waitForFunction(() => window.lastScan !== undefined);
  assert.equal(await page.evaluate(() => window.lastScan), reply);
  await page.waitForFunction(() => !document.querySelector("dialog") && window.lastTrack.readyState === "ended");
  // Scanning fills the form only. The dummy document never enters storage.
  assert.equal(await page.evaluate(() => window.lastTrack.readyState),"ended");
  console.log("Local QR camera: cancellation, late permission, identity, foreign and matching reply passed");
}
