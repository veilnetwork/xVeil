// Simulate a Pages rollout where the new worker is visible before every
// corresponding asset. Do not execute the deliberately mismatched file.
import { chromium } from "playwright-core";
import { createServer } from "node:http";
import { readFileSync } from "node:fs";
import { once } from "node:events";
import assert from "node:assert/strict";

const root = process.env.XVEIL_WEB_ROOT || "build/web";
const prefix = "/xVeil/app/";
const worker = readFileSync(root+"/sw.js","utf8");
const expected = readFileSync(root+"/offline.js","utf8");
let update = false, mismatch = false, mismatches = 0;
const site = createServer((req,res)=>{
  const path = new URL(req.url,"http://localhost").pathname;
  res.setHeader("Cache-Control","no-store");
  if (path === "/test" || path === prefix+"test") {
    res.setHeader("Content-Type","text/html");
    return res.end("<title>Update test</title>");
  }
  if (!path.startsWith(prefix)) return res.writeHead(404).end();
  const file = path.slice(prefix.length);
  try {
    if (file.endsWith(".js")) res.setHeader("Content-Type","text/javascript");
    if (file === "sw.js") return res.end(update ? worker.replace("version = prefix + '","version = prefix + 'next-") : worker);
    if (file === "offline.js" && mismatch) {
      mismatches++;
      return res.end(expected+"// wrong build");
    }
    res.end(readFileSync(root+"/"+file));
  } catch { res.writeHead(404).end(); }
});
const browser = await chromium.launch({channel:"chrome",headless:true});
try {
  site.listen(0,"127.0.0.1");
  await once(site,"listening");
  const origin = "http://127.0.0.1:"+site.address().port;
  const page = await browser.newPage();
  await page.goto(origin+prefix+"test");
  assert.ok(await page.evaluate(async()=>{
    await navigator.serviceWorker.register("./sw.js");
    return Promise.race([
      navigator.serviceWorker.ready.then(reg=>!!reg.active),
      new Promise(resolve=>setTimeout(()=>resolve(false),15000)),
    ]);
  }), "initial worker did not activate");
  await page.reload();
  const initial = await page.evaluate(async()=> (await caches.keys())[0]);
  assert.ok(initial.startsWith("xveil:"+origin+prefix+":"));
  const install = () => page.evaluate(async()=>{
    const reg = await navigator.serviceWorker.ready;
    const event = new Promise(resolve=>reg.onupdatefound=()=>{
      const next = reg.installing;
      next.onstatechange = ()=>{
        if (["installed","redundant","activated"].includes(next.state)) resolve(next.state);
      };
    });
    await reg.update();
    return Promise.race([event,new Promise(resolve=>setTimeout(()=>resolve("timeout"),10000))]);
  });
  update = mismatch = true;
  assert.equal(await install(),"redundant");
  assert.ok(mismatches);
  assert.equal(await page.evaluate(async()=> (await fetch("./offline.js")).text()),expected);
  assert.ok(await page.evaluate(async key=>(await caches.open(key)).delete("./offline.js"),initial));
  const read = () => page.evaluate(async()=>fetch("./offline.js").then(r=>r.text()).catch(()=>null));
  assert.equal(await read(),null);
  mismatch = false;
  assert.equal(await read(),expected);
  await page.context().setOffline(true);
  assert.equal(await read(),expected);
  await page.context().setOffline(false);
  assert.equal(await install(),"installed");
  assert.ok(await page.evaluate(async key=>caches.has(key),initial));
  await page.goto(origin+"/test");
  const remaining = await page.evaluate(async key=>{
    for (let i=0; i<100 && await caches.has(key); i++) {
      await new Promise(resolve=>setTimeout(resolve,100));
    }
    return caches.keys();
  },initial);
  assert.equal(remaining.length,1);
  assert.ok(remaining[0].startsWith("xveil:"+origin+prefix+":next-"));
  console.log("Rejected mixed build, retained running client, activated complete update after leaving scope");
} finally {
  await browser.close();
  site.close();
}
