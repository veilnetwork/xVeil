import { ui } from "./language.js";
import { linkFrames } from "./link-frames.js";
import jsQR from "jsqr";
import { contactId, linkGrant } from "./invite.js";

// Each camera session belongs to one step. Never put unrecognized QR content
// into the form or send a frame to a remote decoder.
let active;
export function stopPairCamera() {
  active?.();
}

export function scanPairCode(expected) {
  stopPairCamera();
  if (!navigator.mediaDevices?.getUserMedia) return Promise.resolve("unavailable");
  return new Promise(resolve => {
    const collect = expected && linkFrames(expected);
    const dialog = document.createElement("dialog");
    dialog.style.cssText = "background:#172128;color:white;border:0;border-radius:20px;max-width:min(90vw,540px);box-sizing:border-box;font:16px sans-serif";
    const title = document.createElement("strong");
    title.textContent = expected ? ui("Покажите QR-код ответа", "Show the response QR code") : ui("Покажите QR-код своей личности", "Show your identity QR code");
    dialog.setAttribute("aria-label", title.textContent);
    const video = document.createElement("video");
    video.playsInline = video.muted = true;
    video.style.cssText = "display:block;width:100%;max-height:55vh;margin:12px auto";
    const hint = document.createElement("p");
    hint.setAttribute("role", "status");
    hint.textContent = ui("Кадры обрабатываются на этом устройстве.", "Frames are processed on this device.");
    const cancel = document.createElement("button");
    cancel.style.cssText = "font:inherit;border:0;border-radius:20px;padding:12px 24px;background:#90ddcd;color:#00382f";
    cancel.textContent = ui("Закрыть камеру", "Close camera");
    dialog.append(title, video, hint, cancel);
    const canvas = document.createElement("canvas");
    const ctx = canvas.getContext("2d", {willReadFrequently:true});
    let stream, timer, closed = false;
    const stop = media => media?.getTracks().forEach(track => track.stop());
    function finish(value = "") {
      if (closed) return;
      closed = true;
      active = undefined;
      clearTimeout(timer);
      clearTimeout(deadline);
      document.removeEventListener("visibilitychange", hide);
      window.removeEventListener("pagehide", hide);
      stop(stream);
      video.srcObject = null;
      canvas.width = 0;
      dialog.remove();
      resolve(value);
    }
    const hide = () => finish();
    active = hide;
    let deadline = setTimeout(() => finish("timeout"), 60000);
    let series = false;
    dialog.oncancel = cancel.onclick = hide;
    document.addEventListener("visibilitychange", hide);
    window.addEventListener("pagehide", hide);

    function readFrame() {
      if (closed) return;
      try {
        if (video.readyState >= 2 && video.videoWidth && video.videoHeight) {
          const scale = Math.min(1, 1280 / Math.max(video.videoWidth, video.videoHeight));
          const w = canvas.width = Math.round(video.videoWidth * scale);
          const h = canvas.height = Math.round(video.videoHeight * scale);
          ctx.drawImage(video, 0, 0, w, h);
          const text = jsQR(ctx.getImageData(0, 0, w, h).data, w, h,
            {inversionAttempts:"dontInvert"})?.data;
          if (text) {
            if (expected ? linkGrant(text, expected) : contactId(text)) return finish(text);
            const result = collect && collect(text);
            if (result?.uri) return finish(result.uri);
            if (result) {
              if (!series) {
                series = true;
                clearTimeout(deadline);
                deadline = setTimeout(() => finish("timeout"), 120000);
              }
              const progress = ui("Получено частей: ", "Parts received: ") + result.received + ui(" из ", " of ") + result.count +
                ui(". Держите камеру перед экраном.", ". Keep the camera pointed at the screen.");
              if (hint.textContent !== progress) hint.textContent = progress;
              timer = setTimeout(readFrame, 220);
              return;
            }
            const message = expected
              ? ui("Нужен действующий ответ для выбранной личности. Проверьте код или вставьте его вручную.", "A valid response for the selected identity is required. Check the code or paste it manually.")
              : ui("Нужен QR-код контакта вашей личности из профиля xVeil.", "Use the contact QR code for your identity from your xVeil profile.");
            if (hint.textContent !== message) hint.textContent = message;
          }
        }
        timer = setTimeout(readFrame, 220);
      } catch {
        finish("unavailable");
      }
    }

    async function open() {
      try {
        document.body.append(dialog);
        dialog.showModal();
        stream = await navigator.mediaDevices.getUserMedia({
          audio:false, video:{facingMode:{ideal:"environment"},width:{ideal:1280}},
        });
        // Permission may arrive after cancellation, expiry or navigation.
        if (closed) return stop(stream);
        for (const track of stream.getVideoTracks()) {
          track.onended = () => finish("unavailable");
        }
        video.srcObject = stream;
        await video.play();
        readFrame();
      } catch (e) {
        finish(e.name === "NotAllowedError" ? "denied" : "unavailable");
      }
    }
    void open();
  });
}
