// The reference-ask path from the page down to the conversation. Pins the WIRING at
// every hop, because a unit test of any single hop would pass with the others unwired -
// which is how earlier increments in this work went wrong.
import assert from "node:assert/strict";
import { test } from "node:test";
import { readFileSync } from "node:fs";

const read = (p) => readFileSync(new URL(p, import.meta.url), "utf8");

test("the page offers an ask for a reference and a save for inline bytes", () => {
  const dart = read("../lib/communities.dart");
  // A reference carries no bytes, so it must not be offered as a download.
  assert.match(dart, /if \(att\['reference'\] == true\)/);
  assert.match(dart, /_fetchVeilReference\(\s*cid\.toJS,\s*gid\.toJS,\s*\(att\['channelId'\] as String\?\)\?\.toJS,\s*\(att\['channelEpoch'\] as int\?\)\?\.toJS,\s*\)/);
  assert.match(dart, /'Запросить \$name'/);
  // And the inline path still saves directly.
  assert.match(dart, /_saveVeilFile\(name\.toJS, \(att\['data'\] as String\)\.toJS\)/);
  // The row supplies its own context: a StatelessWidget has no `context` getter.
  assert.match(dart, /builder: \(rowContext\) =>/);
});

test("the ask reaches the conversation through the ordinary send action", () => {
  const js = read("../src/browser.js");
  assert.match(js, /globalThis\.fetchVeilReference = async \(cid, gid, channelId, epoch\)/);
  assert.match(js, /current\.send\(target, "fetchReference", \{ cid, gid, channelId, epoch, request \}\)/);
  assert.match(js, /if\(action==="fetchReference"\)/);
  assert.match(js, /await dialog\.chat\.fetchReference\(body\.cid,body\.gid,body\.channelId,body\.epoch\)/);
  // The answer must travel as a STRING: the page's handler only forwards strings, and
  // an object notification would be dropped.
  assert.match(js, /session\.notify\("reference:"\+\(sent\?"sent":"refused"\)\+":"\+body\.request\)/);
  assert.match(js, /data\.startsWith\("reference:"\)/);
  assert.match(js, /pendingReferences\.get\(request\)\?\.\(status\)/);
  // The selected id is published for the helper, which runs where `selected` is not in scope.
  assert.match(js, /globalThis\.veilReferenceTarget = selected/);
});

test("the ask reports sending, never receipt", () => {
  const js = read("../src/browser.js");
  const from = js.indexOf("globalThis.fetchVeilReference");
  // stopVeil is defined ABOVE the helper, so slicing to it produced an empty range.
  // Take the helper up to the next global assignment instead.
  const rest = js.slice(from);
  const next = rest.indexOf("\nglobalThis.", 1);
  const body = next < 0 ? rest : rest.slice(0, next);
  assert.ok(body.length > 0);
  // Only sent/refused are resolved; there is no success-on-bytes path here.
  assert.match(body, /resolve\(status === "sent"\)/);
  assert.match(body, /resolve\(false\)/);
  assert.match(body, /pendingReferences\.delete\(request\)/);
  // Judge the CODE, not the comment that states the rule.
  const code = body.replace(/\/\/[^\n]*/g, "");
  assert.ok(
    !/\.bytes|file\.bytes|saveVeilFile/.test(code),
    "the ask must not handle or claim payload arrival",
  );
});
