import assert from "node:assert/strict";

// A Promise itself is truthy in waitForFunction, including one resolving
// to false. Poll the resolved RTP counters from the test process instead.
async function waitForMedia(page,check,timeout) {
  const deadline=Date.now()+timeout;
  do {
    if(await page.evaluate(check)) return;
    await page.waitForTimeout(100);
  } while(Date.now()<deadline);
  console.error(await page.evaluate(async()=>{
    const media=document.querySelector("dialog audio");
    const stats=window.pc?[...(await pc.getStats()).values()].filter(s=>s.type==="inbound-rtp")
      .map(s=>[s.kind,s.totalSamplesReceived,s.totalAudioEnergy,s.framesDecoded]):[];
    return {paused:media?.paused,muted:media?.muted,time:media?.currentTime,stats};
  }));
  throw Error("No decoded inbound media within the call deadline");
}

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
      if(constraints.video) window.cameraTrack=s.getVideoTracks()[0];
      return s;
    };
    navigator.mediaDevices.getDisplayMedia=async ()=>{
      const canvas=document.createElement("canvas");
      canvas.width=480;
      canvas.height=270;
      const s=canvas.captureStream(12);
      window.screenTrack=s.getVideoTracks()[0];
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
      await waitForMedia(client,async()=>{
        const audio=document.querySelector("dialog audio");
        return window.pc && pc.connectionState==="connected" &&
          !audio.paused && !audio.muted && audio.currentTime>0 &&
          [...(await pc.getStats()).values()].some(e=>e.type==="inbound-rtp" &&
            e.kind==="audio" && e.totalSamplesReceived>0 && e.totalAudioEnergy>0);
      },15000);
      assert.equal(await client.evaluate(()=>tracks.some(t=>t.kind==="video")),false);
    }
    await click(a,"Завершить");
    await idle();
    await a.evaluate(id=>globalThis.dialVeil(id,true),target);
    await click(a,"Позвонить");
    await click(b,"Принять");
    for(const client of clients){
      await waitForMedia(client,async()=>{
        if(!window.pc || pc.connectionState!=="connected") return false;
        const stats=[...(await pc.getStats()).values()].filter(e=>e.type==="inbound-rtp");
        const audio=document.querySelector("dialog audio");
        const video=document.querySelector("dialog video");
        return audio.currentTime>0 && !audio.paused && !audio.muted &&
          video.currentTime>0 && !video.hidden && stats.some(e=>e.kind==="audio" && e.packetsReceived>10 && e.totalSamplesReceived>0)
          && stats.some(e=>e.kind==="video" && e.framesDecoded>5);
      },18000);
    }
    await click(a,"Выключить микрофон");
    assert.equal(await a.evaluate(()=>pc.getSenders().find(s=>s.track?.kind==="audio").track.enabled),false);
    await click(a,"Включить микрофон");
    await click(a,"Показать экран");
    // WebRTC can rescale a 640x480 camera to 480x360 before switching.
    // Verify the exact sender track and the remote frame aspect, not width.
    await a.waitForFunction(()=>window.screenTrack && pc.getSenders().some(s=>s.track===screenTrack)
      && !cameraTrack.enabled && screenTrack.readyState==="live",null,{timeout:8000});
    const aspect=async ratio=>b.waitForFunction(ratio=>{
      const video=document.querySelector("dialog video");
      return video && !video.hidden && Math.abs(video.videoWidth/video.videoHeight-ratio)<0.04;
    },ratio,{timeout:8000});
    const cameraRatio=await a.evaluate(()=>{
      const {width,height}=cameraTrack.getSettings();
      return width/height;
    });
    assert.ok(Math.abs(cameraRatio-480/270)>0.08);
    await aspect(480/270);
    await click(a,"Остановить показ");
    await a.waitForFunction(()=>pc.getSenders().some(s=>s.track===cameraTrack) &&
      cameraTrack.enabled && screenTrack.readyState==="ended",null,{timeout:8000});
    await aspect(cameraRatio);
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
