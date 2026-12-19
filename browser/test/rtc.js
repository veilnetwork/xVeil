import assert from "node:assert/strict";

export async function testCalls(a,b,target) {
  const clients=[a,b];
  for(const client of clients) await client.evaluate(()=>{
    const Native=RTCPeerConnection;
    window.tracks=[];
    window.RTCPeerConnection=class extends Native {
      constructor(config){super(config);window.pc=this;}
    };
    const get=navigator.mediaDevices.getUserMedia.bind(navigator.mediaDevices);
    navigator.mediaDevices.getUserMedia=async constraints=>{
      const s=await get(constraints);
      tracks.push(...s.getTracks());
      return s;
    };
    navigator.mediaDevices.getDisplayMedia=async ()=>{
      const canvas=document.createElement("canvas");
      canvas.width=480;
      canvas.height=270;
      const s=canvas.captureStream(12);
      tracks.push(...s.getTracks());
      const paint=()=>{
        if(s.getTracks()[0].readyState!=="live") return;
        canvas.getContext("2d").fillRect(0,0,480,270);
        requestAnimationFrame(paint);
      };
      paint();
      return s;
    };
  });
  const click=(page,name)=>page.locator("dialog").getByRole("button",{name,exact:true}).click({timeout:8000});
  const idle=()=>Promise.all(clients.map(p=>p.waitForFunction(()=>!document.querySelector("dialog") &&
    window.tracks.every(t=>t.readyState==="ended"),null,{timeout:5000})));
  try {
    await a.evaluate(id=>globalThis.dialVeil(id,false),target);
    await click(a,"Позвонить");
    await b.waitForSelector("dialog",{timeout:8000});
    assert.equal(await b.evaluate(()=>window.tracks.length),0);
    await click(b,"Отклонить");
    await idle();
    await a.evaluate(id=>globalThis.dialVeil(id,false),target);
    await click(a,"Позвонить");
    await click(b,"Принять");
    for(const client of clients) {
      await client.waitForFunction(async()=>{
        const video=document.querySelector("dialog video");
        return window.pc && pc.connectionState==="connected" &&
          !video.paused && !video.muted && video.currentTime>0 &&
          [...(await pc.getStats()).values()].some(e=>e.type==="inbound-rtp" &&
            e.kind==="audio" && e.totalSamplesReceived>0 && e.totalAudioEnergy>0);
      },null,{timeout:15000});
      assert.equal(await client.evaluate(()=>tracks.some(t=>t.kind==="video")),false);
    }
    await click(a,"Завершить");
    await idle();
    await a.evaluate(id=>globalThis.dialVeil(id,true),target);
    await click(a,"Позвонить");
    await click(b,"Принять");
    for(const client of clients){
      await client.waitForFunction(async()=>{
        if(!window.pc || pc.connectionState!=="connected") return false;
        const stats=[...(await pc.getStats()).values()].filter(e=>e.type==="inbound-rtp");
        return stats.some(e=>e.kind==="audio" && e.packetsReceived>10 && e.totalSamplesReceived>0)
          && stats.some(e=>e.kind==="video" && e.framesDecoded>5);
      },null,{timeout:18000});
    }
    await click(a,"Выключить микрофон");
    assert.equal(await a.evaluate(()=>pc.getSenders().find(s=>s.track?.kind==="audio").track.enabled),false);
    await click(a,"Включить микрофон");
    await click(a,"Показать экран");
    await b.waitForFunction(()=>document.querySelector("dialog video")?.videoWidth===480,null,{timeout:8000});
    assert.equal(await a.evaluate(()=>tracks.find(t=>t.kind==="video").enabled),false);
    await click(a,"Остановить показ");
    assert.equal(await a.evaluate(()=>tracks.find(t=>t.kind==="video").enabled),true);
    await b.waitForFunction(()=>document.querySelector("dialog video")?.videoWidth>480,null,{timeout:8000});
    await click(b,"Завершить");
    await idle();
    await a.evaluate(id=>globalThis.dialVeil(id,false),target);
    await click(a,"Позвонить");
    await b.waitForSelector("dialog",{timeout:8000});
    await a.evaluate(()=>{
      globalThis.dialog=[];
      globalThis.clearVeilSelection();
    });
    await idle();
    await a.evaluate(id=>globalThis.findVeil(id),target);
    await a.waitForFunction(()=>globalThis.dialog.includes("chat:ready"),null,{timeout:8000});
    console.log("WebRTC: leaving while ringing, declined call, bidirectional audio + video RTP, mute, canvas sharing and cleanup passed");
  } catch(e) {
    for(const c of clients) console.error(await c.evaluate(()=>[document.querySelector("dialog h2")?.textContent,
      window.pc?.connectionState,window.pc?.signalingState,window.dialog?.slice(-4).map(s=>s.slice(0,16))]));
    throw e;
  }
}
