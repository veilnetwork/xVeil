import {readFileSync, renameSync, writeFileSync, existsSync} from "node:fs";
import assert from "node:assert/strict";

// Render the actual packaged native page in a second isolated Chromium
// context. Only the native MessagingService can exchange its signaling frames.
// No user camera, microphone, public signaling or TURN service is involved.
export async function nativeMedia(browser, client, peer, path) {
  const view=await browser.newPage();
  let incoming=0, outgoing=0, closed=false;
  try {
    await view.route("**/*",route=>route.request().url()==="https://xveil.invalid/"
      ? route.fulfill({contentType:"text/html; charset=utf-8",body:readFileSync(path)})
      : route.abort());
    await view.exposeFunction("postFrame",text=>{
      const event=JSON.parse(text);
      if(event==="closed") {closed=true;return;}
      if(typeof event==="string")return;
      writeFileSync(path+".tmp",text,{mode:0o600});
      renameSync(path+".tmp",path+".from"+outgoing++);
    });
    await view.addInitScript(()=>{
      window.XVeilCall={postMessage:s=>window.postFrame(s)};
    });
    const observe=()=>{
      const Peer=window.RTCPeerConnection;
      window.RTCPeerConnection=class extends Peer {
        constructor(...args){super(...args);window.testPeer=this;}
      };
    };
    await view.addInitScript(observe);
    await client.evaluate(observe);
    await view.goto("https://xveil.invalid/");
    await view.evaluate(id=>window.startCall(id,true,null,null),peer);
    const click=(page,name)=>page.locator("dialog").getByRole("button",{name,exact:true}).click({timeout:8000});
    await click(view,"Позвонить");
    const hasMedia=async()=>{
      if(window.testPeer?.connectionState!=="connected") return false;
      const stats=[...(await window.testPeer.getStats()).values()].filter(s=>s.type==="inbound-rtp");
      const audio=document.querySelector("dialog audio"),video=document.querySelector("dialog video");
      return audio?.currentTime>0 && !audio.paused && !audio.muted && video?.currentTime>0 &&
             !video.hidden && stats.some(s=>s.kind==="audio" && s.totalSamplesReceived>0 && s.totalAudioEnergy>0) &&
             stats.some(s=>s.kind==="video" && s.framesDecoded>5);
    };
    let answered=false, finished=false;
    const stop=Date.now()+26000;
    while(!closed && Date.now()<stop){
      while(existsSync(path+".to"+incoming)){
        await view.evaluate(s=>window.deliverCall(s),readFileSync(path+".to"+incoming++,"utf8"));
      }
      if(!answered && await client.getByRole("button",{name:"Принять",exact:true}).isVisible()){
        await click(client,"Принять");
        answered=true;
      }
      if(answered && !finished && await view.evaluate(hasMedia) && await client.evaluate(hasMedia)){
        finished=true;
        await click(client,"Завершить");
      }
      await view.waitForTimeout(40);
    }
    assert.ok(finished && closed,"Expected native page audio/video and remote hangup");
    assert.equal(await view.evaluate(()=>testPeer.connectionState),"closed");
    writeFileSync(path+".done","ok");
    console.log("Native WebRTC page: bidirectional audio + video RTP over native signaling and remote teardown");
  } finally {await view.close();}
}
