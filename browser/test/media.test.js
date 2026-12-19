import test from "node:test";
import assert from "node:assert/strict";
import { catalog, cloudCatalog, library, mediaType } from "../src/media.js";

test("library lists only available media without forwarding bytes or storage keys",()=>{
  assert.equal(mediaType("one.Mp3"),"audio/mpeg");
  for(const name of ["bad.svg","a.m3u8","x.html","jpg","__proto__","a.png.html","a.mov.exe"])
    assert.equal(mediaType(name),undefined);
  assert.deepEqual(catalog([
    {i:"1",b:"one.JPG",data:"abc"},
    {i:"2",b:"unloaded.mp4",manifest:{}},
    {i:"3",b:"text.mp3"},
    {i:"4",b:"deleted.wav",expired:true},
    {i:"5",b:"loaded.webm",slot:"secret"},
    {i:"6",b:"doc.html",data:"abc"},
  ]),[{id:"5",name:"loaded.webm"},{id:"1",name:"one.JPG"}]);
});

test("late replies cannot reopen the viewer after changing conversations",()=>{
  const requests=[];
  const media=library((_,data)=>requests.push(data));
  media.open();
  media.open();
  media.receive({...requests[0],catalog:[]});
  media.close();
  media.receive({...requests[1],catalog:[]});
});

test("cloud viewer binds the selected version and does not index trash, folders or unsupported files",()=>{
  const entry={id:"one",type:"file",cid:"content",name:"clip.mp4",modified:10,revision:1,source:"self",slot:"secret"};
  const list=cloudCatalog([entry,{...entry,type:"trash"},{...entry,type:"folder"},
    {...entry,source:null},{...entry,name:"clip.svg"},{...entry,source:"peer",modified:12}],"self");
  assert.deepEqual(list.map(r=>r.remote),[true,false]);
  assert.ok(!JSON.stringify(list).includes("secret"));
  for (const change of [{revision:2},{cid:"new"},{modified:11},{name:"renamed.mp4"},{source:"other"}]) {
    assert.notEqual(cloudCatalog([{...entry,...change}],"self")[0].id,list[1].id);
  }
});
