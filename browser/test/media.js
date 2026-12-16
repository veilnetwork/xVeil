import assert from "node:assert/strict";

function wav(samples) {
  const b=Buffer.alloc(44+samples);
  b.write("RIFF");
  b.writeUInt32LE(36+samples,4);
  b.write("WAVEfmt ",8);
  b.writeUInt32LE(16,16);
  b.writeUInt16LE(1,20);
  b.writeUInt16LE(1,22);
  b.writeUInt32LE(8000,24);
  b.writeUInt32LE(8000,28);
  b.writeUInt16LE(1,32);
  b.writeUInt16LE(8,34);
  b.write("data",36);
  b.writeUInt32LE(samples,40);
  for(let i=0;i<samples;i++) b[i+44]=128+Math.round(20*Math.sin(i/4));
  return b.toString("base64");
}

export async function testMedia(page,other,id,otherId,send,reopen,select){
  const files=await other.evaluate(async()=>{
    const canvas=document.createElement("canvas");
    canvas.width=160;
    canvas.height=90;
    const stream=canvas.captureStream(12);
    const rec=new MediaRecorder(stream,{mimeType:"video/webm;codecs=vp8"});
    const bytes=new Promise(res=>rec.ondataavailable=e=>res(e.data));
    rec.start();
    for(let i=0;i<9;i++){
      canvas.getContext("2d").fillRect(5*i,0,20,20);
      await new Promise(resolve=>setTimeout(resolve,100));
    }
    rec.stop();
    const data=new Uint8Array(await (await bytes).arrayBuffer());
    stream.getTracks().forEach(t=>t.stop());
    return [{"name":"clip.webm",data:btoa(String.fromCharCode(...data))},
      {"name":"snapshot.png",data:canvas.toDataURL().split(",")[1]}];
  });
  files.push({name:"short.wav",data:wav(8000)});
  const line=async (name,available)=> (await page.waitForFunction(([name,available])=>{
    const latest=globalThis.dialog.findLast(e=>e.startsWith("chat:lines:"));
    return latest && JSON.parse(latest.slice(11)).find(l=>l.b===name && (!available || l.available))?.i;
  },[name,available],{timeout:25000})).jsonValue();
  for(const file of files) {
    await send(other,id,"file",JSON.stringify(file));
    await line(file.name);
  }
  await send(other,id,"offer",JSON.stringify({name:"long.wav",data:wav(140000)}));
  const mid=await line("long.wav");
  await send(page,otherId,"fetch",mid);
  await line("long.wav",true);
  await reopen();
  await select(page,otherId);
  await line("long.wav",true);
  await page.evaluate(id=>globalThis.openVeilMedia(id),otherId);
  const box=page.locator("dialog.xv-library");
  const click=name=>box.getByRole("button",{name,exact:true}).click({timeout:5000});
  await click("Видео");
  assert.equal(await box.locator("nav button").count(),1);
  await click("clip.webm");
  await page.waitForFunction(()=>document.querySelector("dialog video")?.videoWidth===160,null,{timeout:5000});
  await click("Фото");
  await click("snapshot.png");
  await page.waitForFunction(()=>document.querySelector("dialog img")?.naturalWidth===160,null,{timeout:5000});
  await click("Музыка");
  assert.equal(await box.locator("nav button").count(),2);
  await click("long.wav");
  await page.waitForFunction(()=>document.querySelector("dialog audio")?.currentTime>0,null,{timeout:5000});
  await page.evaluate(()=>{
    window.previousPlayer=document.querySelector("dialog audio");
    previousPlayer.currentTime=previousPlayer.duration-0.1;
  });
  await page.waitForFunction(()=>document.querySelector("dialog strong")?.textContent==="short.wav" &&
    document.querySelector("dialog audio")?.currentTime>0,null,{timeout:5000});
  assert.equal(await page.evaluate(()=>previousPlayer.paused && !previousPlayer.hasAttribute("src")),true);
  await page.evaluate(()=>globalThis.clearVeilSelection());
  assert.equal(await box.count(),0);
  console.log("Chat library: encrypted reload, video, photo, audio seek, next track and cleanup passed");
}
