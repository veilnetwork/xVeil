// Build an immutable cache per package, scoped to this Pages subdirectory.
import { createHash } from "node:crypto";
import {
  readdirSync,
  readFileSync,
  writeFileSync,
  copyFileSync,
} from "node:fs";
copyFileSync(
  "../android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png",
  "build/web/192.png",
);
copyFileSync(
  "../macos/Runner/Assets.xcassets/AppIcon.appiconset/app_icon_512.png",
  "build/web/512.png",
);
// Flutter's default web font is fetched remotely even with a local renderer.
// Include the regular and medium faces and their license in the immutable asset cache.
const manifestPath = "build/web/assets/FontManifest.json";
const manifest = JSON.parse(readFileSync(manifestPath));
const fonts = [];
const roboto = "node_modules/@expo-google-fonts/roboto/";
for (const face of ["400Regular", "500Medium"]) {
  const name = "Roboto_" + face + ".ttf";
  copyFileSync(roboto + face + "/" + name, "build/web/assets/" + name);
  fonts.push({ asset: name, weight: parseInt(face, 10) });
}
copyFileSync(roboto + "LICENSE_FONT", "build/web/assets/Roboto-LICENSE.txt");
copyFileSync("node_modules/jsqr/LICENSE", "build/web/assets/jsQR-LICENSE.txt");
const emoji = "node_modules/@expo-google-fonts/noto-emoji/";
const emojiFile = "NotoEmoji_400Regular.ttf";
copyFileSync(emoji + "400Regular/" + emojiFile, "build/web/assets/" + emojiFile);
copyFileSync(emoji + "LICENSE_FONT", "build/web/assets/NotoEmoji-LICENSE.txt");
writeFileSync(
  manifestPath,
  JSON.stringify([
    ...manifest.filter((f) => !["Roboto","NotoEmoji"].includes(f.family)),
    { family: "Roboto", fonts },
    { family: "NotoEmoji", fonts: [{asset:emojiFile,weight:400}] },
  ]),
);
process.chdir("build/web");
const files = readdirSync(".", { recursive: true, withFileTypes: true })
  .filter((e) => e.isFile())
  .map((e) => e.parentPath + "/" + e.name)
  .map((s) => s.replaceAll("\\", "/").replace(/^\.\//, ""))
  .filter(
    (s) =>
      !/(^\.|^sw\.js$|\.symbols$|\.map$|\.d\.ts$|flutter_service_worker\.js$)/.test(
        s,
      ),
  )
  .sort();
const hash = createHash("sha256");
const integrity = {};
for (const file of files) {
  const bytes = readFileSync(file);
  hash.update(file).update(bytes);
  integrity[file] = "sha256-" + createHash("sha256").update(bytes).digest("base64");
}
writeFileSync(
  "sw.js",
  `
const prefix = 'xveil:' + self.registration.scope + ':';
const version = prefix + '${hash.digest("hex")}';
const files = ${JSON.stringify(files)};
const integrity = ${JSON.stringify(integrity)};
const asset = path => new Request(new URL(path, self.registration.scope), {
  integrity: integrity[path], cache: 'reload', mode: 'same-origin', redirect: 'error'
});
// A rolling deployment may serve a new worker alongside stale assets.
// Cache.addAll commits only after every response passed its integrity check.
self.oninstall = event => event.waitUntil(caches.open(version).then(cache => cache.addAll(files.map(asset))));
self.onactivate = event => event.waitUntil(caches.keys().then(keys =>
  Promise.all(keys.filter(k=>k.startsWith(prefix) && k!==version).map(k=>caches.delete(k)))));
self.onfetch = event => {
  const request = event.request;
  if (request.method !== 'GET' || !request.url.startsWith(self.registration.scope)) return;
  const path = new URL(request.url).pathname.slice(new URL(self.registration.scope).pathname.length) || 'index.html';
  if (!files.includes(path)) return;
  event.respondWith(caches.open(version).then(async cache => {
    const hit = await cache.match(path);
    if (hit) return hit;
    const response = await fetch(asset(path));
    if (response.ok) {
      // Quota exhaustion must not prevent use of the verified online copy.
      await cache.put(path, response.clone()).catch(() => {});
    }
    return response;
  }));
};
`,
);
