import { deviceHistory } from "../src/device-sync.js";
import { groupFrames } from "../src/spaces.js";
import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import init, {verify_device_authority} from "../web/protocol/veil.js";
import { compile } from "../build/web/protocol/space.mjs";

let clockOffset=0;
test.before(async t=>{
  await init({module_or_path:readFileSync("web/protocol/veil_bg.wasm")});
  globalThis.xveilVerifyDeviceAuthority = verify_device_authority;
  const app = await compile(readFileSync("build/web/protocol/space.wasm"));
  // Dart/Wasm captures Date.now at instantiation. Forward later clock changes.
  const realNow=Date.now;
  const forward=t.mock.method(Date,"now",()=>realNow()+clockOffset);
  try { (await app.instantiate({})).invokeMain(); }
  finally { forward.mock.restore(); }
});

test("device group is bound to the pairing manifest and signed roster", async () => {
  const {m,c,g,file,missing,mismatch,cloud} = JSON.parse(execFileSync("dart",["tool/mint_read_bundle.dart","devices"]));
  const pin = Buffer.concat([Buffer.from(m.gid,"hex"),
    createHash("sha256").update(JSON.stringify(m)).digest(), Buffer.alloc(32)]);
  const verify = (rows, member=3, manifest=m, anchor=pin) =>
    globalThis.xveilDeviceRoster(JSON.stringify({m:manifest,c:rows}),
      Uint8Array.from(anchor), new Uint8Array(32).fill(member));
  const active = c.slice(0,2);
  assert.equal(JSON.parse(verify(active)).chain.length,2);
  assert.equal(verify(c), "");
  assert.equal(JSON.parse(verify(c,4)).chain.length,3);
  assert.equal(verify(active,5),"");
  assert.equal(verify([c[1]],4),"");
  assert.equal(verify(active,3,{...m,ts:123}),"");
  const wrong = Buffer.from(pin);
  wrong[32] ^= 1;
  assert.equal(verify(active,3,m,wrong),"");
  assert.equal(verify([{...c[0],sig:c[1].sig},c[1]]),"");
  assert.equal(verify(active,3,m,new Uint8Array()),"");

  const local="03".repeat(32), owner="04".repeat(32), peer="a".repeat(64);
  const open=(saved={},allowed=true)=>deviceHistory(Uint8Array.from(pin),local,owner,
    key=>allowed && Buffer.from(key).toString("base64")===g[0].apk,saved);
  const send=(view,rows,log=active)=>{
    let changed=false;
    for(const frame of groupFrames({m,c:log,g:rows},local)){
      const packet=Buffer.concat([Buffer.alloc(32,8),Buffer.from(JSON.stringify(frame))]);
      changed=view.receive(packet)||changed;
    }
    return changed;
  };
  // The event and signed media reference must agree. Metadata alone
  // is not permission to ask the other device for a file.
  for (const row of [missing,mismatch]) {
    const noFile=open();
    assert.equal(send(noFile,[row]),true);
    assert.deepEqual(noFile.messages(peer),[]);
  }
  const withFile=open();
  assert.equal(send(withFile,[{...file,att:mismatch.att}]),false);
  assert.equal(send(withFile,[file]),true);
  const drive=open();
  assert.equal(send(drive,[{...cloud[0],body:cloud[1].body}]),false);
  assert.deepEqual(drive.cloud(),[]);
  assert.ok(send(drive,cloud.slice(0,3)));
  assert.equal(drive.cloud().length,2);
  assert.ok(drive.cloud().every(r=>r.conflict && r.source));
  assert.deepEqual(drive.messages("cloud:note").map(r=>r.cid).sort(),["b".repeat(64),"c".repeat(64)]);
  assert.deepEqual(drive.peers(),[]);
  assert.deepEqual(open(JSON.parse(drive.snapshot()),false).cloud(),[]);
  assert.ok(send(drive,[cloud[3]]));
  assert.equal(drive.cloud().length,2);
  assert.deepEqual(drive.messages("cloud:note").map(r=>r.cid),["c".repeat(64)]);
  assert.ok(send(drive,[cloud[4]]));
  const reopenedDrive=open(JSON.parse(drive.snapshot()));
  assert.ok(send(reopenedDrive,cloud.slice(0,3)));
  assert.deepEqual(reopenedDrive.cloud(),[]);
  assert.deepEqual(reopenedDrive.messages("cloud:note"),[]);
  const loaded=open(JSON.parse(withFile.snapshot()));
  const [attachment]=loaded.messages(peer);
  assert.equal(attachment.name,"history.bin");
  assert.equal(attachment.cid,"b".repeat(64));
  assert.match(attachment.source,/^[a-f0-9]{64}$/);
  assert.equal(send(loaded,[g[2]]),true);
  assert.deepEqual(loaded.messages(peer),[]);
  const outbound=Buffer.from(pin);
  outbound.fill(8,64);
  const publisher=(saved={})=>deviceHistory(Uint8Array.from(outbound),local,owner,()=>true,saved);
  const writer=publisher();
  const line={i:"id",s:123,mine:true,delivered:true,b:"hello"};
  const mirror=(view,fields={})=>view.mirror(peer,{...line,...fields},new Uint8Array(32),
    ()=>new Uint8Array(64));
  assert.equal(mirror(writer),undefined);
  assert.equal(send(writer,[g[0]]),true);
  assert.equal(mirror(writer,{delivered:false}),undefined);
  assert.equal(mirror(writer,{mine:false}),undefined);
  assert.equal(mirror(writer,{manifest:{}}),undefined);
  const readRow=copy=>JSON.parse(JSON.parse(new TextDecoder().decode(copy.packets[0])).b).g[0];
  const first=mirror(writer);
  const row=readRow(first);
  assert.equal(row.seq,0);
  assert.equal(JSON.parse(row.body).p.st,"delivered");
  const restored=publisher(JSON.parse(writer.snapshot()));
  const ack=(view,i,device=8)=>view.receive(Buffer.concat([Buffer.alloc(32,device),
    Buffer.from(JSON.stringify({t:5,b:"",i}))]));
  assert.equal(restored.pending(),1);
  assert.deepEqual(restored.retries(0)[0].packets,first.packets);
  assert.deepEqual(restored.retries(14999),[]);
  assert.equal(restored.retries(15000)[0].id,first.id);
  assert.equal(ack(restored,first.id,7),false);
  assert.equal(ack(restored,first.id+"0"),false);
  assert.equal(send(restored,[g[0]]),true);
  assert.equal(restored.pending(),1);
  assert.equal(ack(restored,first.id),true);
  assert.equal(ack(restored,first.id),false);
  assert.equal(publisher(JSON.parse(restored.snapshot())).pending(),0);
  assert.equal(readRow(mirror(restored)).seq,1);
  const multi=mirror(restored,{b:"hello".repeat(715)});
  assert.ok(multi.packets.length>1);
  const part=JSON.parse(new TextDecoder().decode(multi.packets[0]));
  assert.equal(JSON.parse(part.b).a,1);
  assert.equal(ack(restored,part.fid),false);
  assert.equal(ack(restored,"grpa:"+JSON.parse(part.b).tid),true);
  assert.equal(restored.pending(),1);
  assert.equal(send(restored,[],c),true);
  assert.equal(mirror(restored),undefined);
  assert.equal(restored.pending(),0);
  assert.deepEqual(restored.retries(999999),[]);
  const receiver=publisher();
  const receipts=[];
  function deliver(bundle,device=8) {
    const frames=groupFrames(bundle,local,false,true);
    for(const frame of frames) {
      const packet=Buffer.concat([Buffer.alloc(32,device),Buffer.from(JSON.stringify(frame))]);
      receiver.receive(packet,(dst,ack)=>{
        assert.equal(Buffer.from(dst).toString("hex"),"08".repeat(32));
        receipts.push(ack.i);
      });
    }
    return frames;
  }
  const supported={m,c:active,g:[g[0]],r:[]};
  const frames=deliver(supported);
  const receipt=frames.length===1 ? frames[0].fid : "grpa:"+JSON.parse(frames[0].b).tid;
  assert.deepEqual(receipts,[receipt]);
  deliver(supported);
  deliver(supported,7);
  deliver({...supported,kk:{secret:"unsupported"}});
  deliver({...supported,r:[{}]});
  deliver({...supported,g:[{...g[0],body:"tampered"}]});
  assert.deepEqual(receipts,[receipt,receipt]);
  const delta=deliver({mid:m.gid,mh:pin.subarray(32,48).toString("hex"),g:[g[1]],c:[]});
  assert.equal(delta.length,1);
  assert.equal(receipts[2],delta[0].fid);
  const backlog=publisher();
  assert.ok(send(backlog,[g[0]]));
  const pending=Array.from({length:64},(_,i)=>mirror(backlog,{i:String(i)}));
  assert.equal(backlog.pending(),64);
  assert.equal(mirror(backlog),undefined);
  assert.equal(backlog.retries(1e6).length,4);
  assert.equal(ack(backlog,pending[10].id),true);
  assert.equal(readRow(mirror(backlog)).seq,64);
  assert.equal(backlog.pending(),64);
  const view=open();
  assert.equal(send(open({},false),g),false);
  assert.equal(send(view,[g[0]]),true);
  assert.deepEqual(view.messages(peer),[{s:1700000000000,mine:true,b:"msgMirror"}]);
  assert.equal(send(view,[{...g[1],body:g[0].body}]),false);
  assert.equal(send(view,[g[1]]),true);
  const reopened=open(JSON.parse(view.snapshot()));
  assert.equal(reopened.messages(peer)[0].b,"msgEdit");
  assert.equal(send(reopened,[g[2]]),true);
  assert.deepEqual(reopened.messages(peer),[]);
  send(reopened,[g[0]]);
  assert.deepEqual(reopened.messages(peer),[]);
  assert.equal(send(view,g,c),true);
  assert.deepEqual(view.messages(peer),[]);
  // A verified local removal must fit even when adding its signed control
  // row to the history would exceed the encrypted journal size limit.
  const crowded=JSON.parse(writer.snapshot());
  crowded.g[0].padding="";
  crowded.g[0].padding="x".repeat(1048576-Buffer.byteLength(JSON.stringify(crowded)));
  assert.ok(Buffer.byteLength(JSON.stringify(crowded))<=1048576);
  assert.ok(Buffer.byteLength(JSON.stringify({...crowded,c}))>1048576);
  const full=open(crowded);
  assert.equal(full.messages(peer).length,1);
  assert.equal(send(full,[],[...active,{...c.at(-1),sig:c[0].sig}]),false);
  assert.equal(full.messages(peer).length,1);
  assert.equal(send(full,[],c),true);
  assert.deepEqual(JSON.parse(full.snapshot()).g,[]);
  assert.equal(send(open(JSON.parse(full.snapshot())),[g[0]]),false);
  const removed=open(JSON.parse(view.snapshot()));
  assert.equal(send(removed,[g[0]]),false);
  assert.deepEqual(removed.messages(peer),[]);
});

test("linked cloud writes survive lost receipts, reject stale replacements and retire obsolete blobs",async()=>{
  const {ed25519}=await import("@noble/curves/ed25519.js");
  const {blake3}=await import("@noble/hashes/blake3.js");
  const seed=new Uint8Array(32).fill(13);
  const pk=ed25519.getPublicKey(seed);
  const local=Buffer.from(blake3(pk)).toString("hex");
  const sign=body=>ed25519.sign(body,seed);
  const {m,c,cloud}=JSON.parse(execFileSync("dart",["tool/mint_read_bundle.dart","devices",local]));
  const pin=Buffer.concat([Buffer.from(m.gid,"hex"),
    createHash("sha256").update(JSON.stringify(m)).digest(),Buffer.alloc(32,8)]);
  const open=saved=>deviceHistory(Uint8Array.from(pin),local,"04".repeat(32),()=>false,saved);
  const concurrent=deviceHistory(Uint8Array.from(pin),local,"04".repeat(32),()=>true,
    {m,c:c.slice(0,2),g:cloud.slice(0,3)});
  const merge=concurrent.note("note");
  assert.equal(merge.heads.length,2);
  const edit={operation:"note",name:"Merged",bytes:new TextEncoder().encode("one + two"),
    replace:{id:"note"},version:merge.version};
  const prior=concurrent.snapshot();
  assert.equal(concurrent.publish({...edit,version:"stale"},pk,sign),undefined);
  assert.equal(concurrent.publish({...edit,bytes:new Uint8Array(1048577)},pk,sign),undefined);
  assert.equal(concurrent.snapshot(),prior);
  const merged=concurrent.publish(edit,pk,sign);
  assert.ok(merged);
  assert.equal(concurrent.note("note").heads.length,1);
  assert.equal(concurrent.localFile(merged.cid).revision,3);
  assert.deepEqual(JSON.parse(JSON.parse(concurrent.snapshot()).g.at(-1).body).p.parents,
    ["b".repeat(64),"c".repeat(64)]);
  assert.equal(concurrent.publish(edit,pk,sign),undefined);
  const desk=open({m,c:c.slice(0,2),g:[]});
  assert.ok(desk.publish({name:"Documents"},pk,sign));
  const parent=desk.cloud()[0].id;
  const file={parent,name:"a.txt",bytes:new Uint8Array([5,6])};
  assert.equal(desk.publish({...file,parent:"missing"},pk,sign),undefined);
  assert.equal(desk.publish(file,pk,()=>new Uint8Array(64)),undefined);
  const first=desk.publish(file,pk,sign);
  const restored=open(JSON.parse(desk.snapshot()));
  clockOffset=-600000;
  const delayed=open(JSON.parse(desk.snapshot()));
  clockOffset=0;
  assert.deepEqual(delayed.cloud(),[]);
  delayed.pruneFiles(()=>assert.fail("deferred file pruned"));
  assert.ok(delayed.refreshCloud());
  assert.equal(delayed.refreshCloud(),false);
  assert.deepEqual(delayed.cloud(),restored.cloud());
  assert.equal(delayed.pending(),2);
  const old=restored.localFile(first.cid);
  assert.equal(old.parent,parent);
  assert.equal(restored.pending(),2);
  assert.deepEqual(restored.retries(0).find(r=>r.id===first.id).packets,first.packets);
  const replacement={...file,replace:old,bytes:new Uint8Array([9])};
  const next=restored.publish(replacement,pk,sign);
  assert.equal(restored.localFile(next.cid).revision,2);
  assert.equal(restored.localFile(next.cid).id,old.id);
  assert.equal(restored.publish(replacement,pk,sign),undefined);
  assert.equal(restored.localFile(first.cid),undefined);
  const retired=[];
  restored.pruneFiles(id=>retired.push(id));
  assert.deepEqual(retired,[old.slot]);
  const invalid=open({...JSON.parse(restored.snapshot()),c:[]});
  invalid.pruneFiles(()=>assert.fail("invalid roster must not erase a file"));
  const removed=open({...JSON.parse(restored.snapshot()),c});
  const purge=[];
  removed.pruneFiles(slot=>purge.push(slot));
  assert.deepEqual(purge,[restored.localFile(next.cid).slot]);
  assert.equal(removed.publish(file,pk,sign),undefined);
  assert.equal(removed.localFile(next.cid),undefined);

  const folder=restored.cloud().find(r=>r.id===parent);
  const rename={replace:folder,name:"Renamed",operation:"rename"};
  assert.equal(restored.publish(rename,pk,()=>new Uint8Array(64)),undefined);
  assert.ok(restored.publish(rename,pk,sign));
  assert.equal(restored.publish(rename,pk,sign),undefined);
  assert.ok(restored.publish({parent,name:"Child"},pk,sign));
  const child=restored.cloud().find(r=>r.name==="Child");
  const renamed=restored.cloud().find(r=>r.id===parent);
  const move={operation:"move",replace:renamed,name:renamed.name};
  for(const id of [parent,child.id,"missing",null])
    assert.equal(restored.publish({...move,parent:id},pk,sign),undefined);
  assert.ok(restored.publish({name:"Target"},pk,sign));
  const dest=restored.cloud().find(r=>r.name==="Target");
  assert.ok(restored.publish({...move,parent:dest.id},pk,sign));
  const moved=restored.cloud().find(r=>r.id===parent);
  assert.equal(moved.revision,3);
  assert.equal(moved.parent,dest.id);
  assert.equal(moved.created,folder.created);
  const erase={operation:"delete",replace:moved,name:moved.name,parent:dest.id};
  assert.equal(restored.publish({...erase,parent:null},pk,sign),undefined);
  assert.ok(restored.publish(erase,pk,sign));
  const final=open(JSON.parse(restored.snapshot()));
  assert.equal(final.publish(erase,pk,sign),undefined);
  assert.ok(!final.cloud().some(r=>r.id===parent));
  assert.equal(final.cloud().find(r=>r.id===child.id).parent,dest.id);
  assert.equal(final.localFile(next.cid).parent,dest.id);
  assert.equal(final.localFile(next.cid).slot,restored.localFile(next.cid).slot);
  const initial=final.localFile(next.cid);
  const update={replace:initial,name:"current.txt",operation:"rename",parent:dest.id};
  assert.equal(final.publish({...update,parent:null},pk,sign),undefined);
  assert.equal(final.publish({...update,operation:"move"},pk,sign),undefined);
  const renamedFile=final.publish(update,pk,sign);
  assert.ok(renamedFile);
  assert.equal(renamedFile.cid,undefined);
  const current=final.localFile(next.cid);
  assert.equal(current.name,"current.txt");
  assert.equal(current.manifestName,"a.txt");
  assert.equal(current.revision,initial.revision);
  assert.equal(final.publish(update,pk,sign),undefined);
  assert.equal(final.publish({...file,parent:dest.id,replace:initial},pk,sign),undefined);
  assert.ok(final.publish({replace:current,name:current.name,operation:"move",parent:null},pk,sign));
  const reopened=open(JSON.parse(final.snapshot()));
  reopened.pruneFiles(()=>assert.fail("moving a file must preserve local bytes"));
  assert.equal(reopened.localFile(next.cid).parent,null);
  assert.equal(reopened.localFile(next.cid).slot,initial.slot);
  assert.equal(reopened.localFile(next.cid).manifestName,"a.txt");
  const live=reopened.localFile(next.cid);
  const remove={operation:"trash",replace:live};
  const layout={manifestName:live.manifestName};
  const bytes=new Uint8Array([9]);
  const before=reopened.snapshot();
  assert.equal(reopened.recycle(remove,new Uint8Array([8]),layout,pk,sign),undefined);
  assert.equal(reopened.recycle(remove,bytes,{manifestName:live.name},pk,sign),undefined);
  assert.equal(reopened.recycle({...remove,replace:initial},bytes,layout,pk,sign),undefined);
  assert.equal(reopened.recycle(remove,bytes,layout,pk,()=>new Uint8Array(64)),undefined);
  assert.equal(reopened.snapshot(),before);
  const deletion=reopened.recycle(remove,bytes,layout,pk,sign);
  assert.equal(deletion.trashSlot,live.slot);
  assert.equal(reopened.localFile(next.cid),undefined);
  assert.deepEqual(reopened.messages("cloud:"+live.id),[]);
  reopened.pruneFiles(()=>assert.fail("trash must retain the encrypted copy"));
  const bin=open(JSON.parse(reopened.snapshot()));
  const [backup]=bin.trash();
  assert.ok(backup.restorable);
  assert.equal(bin.trashFile(backup).slot,live.slot);
  const restore={operation:"restore",replace:backup};
  assert.equal(bin.recycle(restore,new Uint8Array([0]),null,pk,sign),undefined);
  assert.ok(bin.recycle(restore,bytes,null,pk,sign));
  assert.equal(bin.recycle(restore,bytes,null,pk,sign),undefined);
  assert.equal(bin.purge(backup),false);
  const after=open(JSON.parse(bin.snapshot()));
  assert.deepEqual(after.trash(),[]);
  assert.equal(after.localFile(next.cid).revision,live.revision+2);
  assert.equal(after.localFile(next.cid).name,live.name);
  assert.equal(after.localFile(next.cid).manifestName,live.manifestName);
  assert.equal(after.localFile(next.cid).slot,live.slot);
  // A replay of every pre-delete event cannot bring back the file. If
  // a newer restoration arrives first, a pending local undo is obsolete.
  const held=JSON.parse(reopened.snapshot());
  const replay=open({...held,g:[...held.g,...JSON.parse(before).g]});
  assert.equal(replay.localFile(next.cid),undefined);
  assert.equal(replay.trash()[0].restorable,true);
  const conflict=open({...held,g:JSON.parse(after.snapshot()).g});
  assert.equal(conflict.trash()[0].restorable,false);
  assert.equal(conflict.trashFile(backup).slot,live.slot);
  assert.equal(conflict.trashFile({...backup,deletedAt:0}),undefined);
  assert.equal(conflict.recycle(restore,bytes,null,pk,sign),undefined);
  assert.ok(conflict.purge(backup));
  conflict.pruneFiles(()=>assert.fail("the newer live entry still needs these bytes"));
  const pending=reopened.pending();
  assert.equal(reopened.purge({...backup,deletedAt:0}),false);
  assert.ok(reopened.purge(backup));
  assert.equal(reopened.pending(),pending);
  const garbage=[];
  reopened.pruneFiles(slot=>garbage.push(slot));
  assert.deepEqual(garbage,[live.slot]);
  assert.equal(open(JSON.parse(reopened.snapshot())).localFile(next.cid),undefined);
});
