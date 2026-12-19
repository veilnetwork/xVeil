import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";
import { compile } from "../build/web/protocol/history.mjs";
import { conversation } from "../src/chat.js";

test("native sealed archive is authenticated in full and imported only into its own chat",async()=>{
  const module=await compile(readFileSync("build/web/protocol/history.wasm"));
  (await module.instantiate({})).invokeMain();
  const raw=Buffer.from(execFileSync("dart",["tool/history_fixture.dart",...(process.env.XVEIL_FULL_ARCHIVE_TEST?["production"]:[])],{encoding:"utf8"}),"base64");
  const owner="a".repeat(64), peer="b".repeat(64);
  const read=(bytes,password="history-password",id=owner)=>globalThis.xveilHistory(Uint8Array.from(bytes),password,id,peer);
  assert.equal(await read(raw,"wrong"),"");
  assert.equal(await read(raw,undefined,peer),"");
  assert.equal(await read(raw.subarray(0,-1)),"");
  const result=await read(raw);
  assert.deepEqual(JSON.parse(result),[{b:"visible",s:1,mine:false}]);
  const events=[];
  const files=new Map();
  const history={
    stageFile(id,data) { if(data) files.set(id,data.slice()); else files.delete(id); },
    readFile(id) { return files.get(id); },
  };
  const dialog=saved=>conversation(peer,assert.fail,e=>events.push(e),saved,history,owner);
  const chat=dialog({accepted:true,lines:[]});
  assert.ok(chat.action(peer,"archive",result));
  const long=Buffer.from(execFileSync("dart",["tool/history_fixture.dart","long"],{encoding:"utf8"}),"base64");
  const complete=await read(long);
  const rows=JSON.parse(complete);
  assert.equal(rows.length,205);
  assert.equal(rows[0].b,"visible");
  assert.equal(rows.at(-1).s,205);
  assert.ok(rows.at(-1).mine);
  assert.equal(await read(long.subarray(0,-1)),"");

  const saved=JSON.parse(chat.snapshot());
  assert.deepEqual(saved.lines,[]);
  events.length=0;
  const reopened=dialog(saved);
  await reopened.present();
  assert.ok(events.includes("chat:archive:"+result));
  assert.ok(reopened.action(peer,"archive",complete));
  const large=JSON.parse(reopened.snapshot());
  assert.equal(large.archive,undefined);
  assert.equal(large.archiveParts.length,1);
  assert.equal(files.size,1);
  events.length=0;
  const again=dialog(large);
  await again.present();
  assert.ok(events.includes("chat:archive:"+complete));
  // Exercise a UTF-8 character crossing a part boundary.
  const text=JSON.stringify([{s:3,mine:true,b:"я".repeat(2200000)}]);
  assert.ok(again.action(peer,"archive",text));
  const split=JSON.parse(again.snapshot());
  assert.equal(split.archiveParts.length,2);
  assert.equal(files.size,2);
  assert.ok(!files.has(large.archiveParts[0]));
  events.length=0;
  await dialog(split).present();
  assert.ok(events.includes("chat:archive:"+text));
  files.delete(split.archiveParts[1]);
  events.length=0;
  const damaged=dialog(split);
  await damaged.present();
  assert.ok(events.includes("chat:ready"));
  assert.ok(events.includes("chat:archiveDamaged"));
  assert.ok(!events.some(e=>e.startsWith("chat:archive:")));
  assert.ok(damaged.action(peer,"archive","[]"));
  assert.equal(files.size,0);
  assert.equal(JSON.parse(damaged.snapshot()).archiveParts,undefined);
  assert.ok(reopened.action(peer,"archive","[]"));
  assert.equal(JSON.parse(reopened.snapshot()).archive,undefined);
});
