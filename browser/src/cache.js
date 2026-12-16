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
for (const file of files) hash.update(file).update(readFileSync(file));
writeFileSync(
  "sw.js",
  `
const prefix = 'xveil:' + self.registration.scope + ':';
const version = prefix + '${hash.digest("hex")}';
const files = ${JSON.stringify(files)};
self.oninstall = event => event.waitUntil(caches.open(version).then(cache => cache.addAll(files)));
self.onactivate = event => event.waitUntil(caches.keys().then(keys =>
  Promise.all(keys.filter(k=>k.startsWith(prefix) && k!==version).map(k=>caches.delete(k)))));
self.onfetch = event => {
  const request = event.request;
  if (request.method !== 'GET' || !request.url.startsWith(self.registration.scope)) return;
  const path = new URL(request.url).pathname.slice(new URL(self.registration.scope).pathname.length) || 'index.html';
  if (!files.includes(path)) return;
  event.respondWith(caches.open(version).then(cache=>cache.match(path)).then(hit=>hit || fetch(request)));
};
`,
);
