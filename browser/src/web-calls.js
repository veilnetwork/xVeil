import { assemble, splitSdp } from "./rtc-wire.js";

// Also embedded by the native app, where the page language defaults to Russian.
const ui = (ru, en) => globalThis.document?.documentElement?.lang === "en" ? en : ru;
const notice=()=>ui("Для звонка откройте чат на обоих устройствах. Прямое соединение может раскрыть ваш IP устройствам собеседника. Без реле доступно не во всех сетях.", "Open the chat on both devices to call. A direct connection can reveal your IP address to your contact’s devices. Calls without relays may not work on every network.");
const stopTracks = stream => stream?.getTracks().forEach(track=>track.stop());

function panel(call,end) {
  const box=document.createElement("dialog");
  box.className="xv-call";
  box.setAttribute("aria-label",ui("Звонок xVeil", "xVeil call"));
  const add=(parent,tag,text)=>{
    const el=document.createElement(tag);
    if(text) el.textContent=text;
    parent.append(el);
    return el;
  };
  const button=(label,fn)=>{
    const b=add(actions,"button",label);
    b.onclick=fn;
    return b;
  };
  add(box,"small","xVeil");
  const status=add(box,"h2");
  status.setAttribute("aria-live","polite");
  add(box,"code",call.peer);
  const info=add(box,"p",notice());
  // An audio call still negotiates a video transceiver for screen sharing.
  // Its empty track can hold a combined video element at currentTime=0.
  const audio=add(box,"audio");
  audio.autoplay=true;
  const remote=add(box,"video");
  remote.muted=true;
  const local=add(box,"video");
  local.muted=true;
  for(const video of [remote,local]){
    video.playsInline=true;
    video.autoplay=true;
    video.hidden=true;
    video.onresize=()=>video.hidden=!video.videoWidth;
  }
  const actions=add(box,"div");
  box.oncancel=e=>{e.preventDefault();end();};
  document.body.append(box);
  box.showModal();
  function show(title,choices,exit=ui("Завершить", "End call")) {
    status.textContent=title;
    actions.replaceChildren();
    for(const [label,fn] of choices) button(label,fn);
    button(exit,end).className="exit";
  }
  return {audio,remote,local,info,show,button,close(){
    for(const el of [audio,remote,local]) el.srcObject=null;
    box.close();
    box.remove();
  }};
}

// One call per login. No media or ICE before explicit consent on both sides.
// The peer ID comes from the authenticated conversation, never from SDP.
export function webCalls(send) {
  let active;
  function reset() {
    const c=active;
    if(!c) return;
    active=undefined;
    clearTimeout(c.timer);
    clearTimeout(c.lost);
    c.pc?.close();
    stopTracks(c.stream);
    c.share?.stop();
    c.ui?.close();
  }
  function finish(c,reason,signal=true) {
    if(active!==c) return;
    if(signal && c.phase!=="prompt" && c.phase!=="checking") tx(c,"end",c.token?{token:c.token}:{});
    const visible=!!c.ui;
    reset();
    if(reason && visible) {
      const idle=active={peer:c.peer,phase:"prompt"};
      idle.ui=panel(idle,reset);
      idle.ui.info.hidden=true;
      idle.ui.show(reason,[],ui("Закрыть", "Close"));
      idle.timer=setTimeout(()=>{if(active===idle)reset();},10000);
    }
  }
  function tx(c,k,more={}) {
    if(active===c) send(c.peer,{v:1,id:c.id,k,...more});
  }
  function phase(c,name,ms) {
    clearTimeout(c.timer);
    c.phase=name;
    if(ms) c.timer=setTimeout(()=>finish(c,ui("Нет ответа", "No answer")),ms);
  }
  function prompt(c) {
    c.ui=panel(c,()=>finish(c));
    const action=c.out?ui("Позвонить", "Call"):ui("Принять", "Accept");
    c.ui.show((c.out?ui("Исходящий ", "Outgoing "):ui("Входящий ", "Incoming "))+(c.video?ui("видеозвонок", "video call"):ui("аудиозвонок", "audio call")),
      [[action,()=>start(c,c.video)],...(!c.out && c.video?[[ui("Только звук", "Audio only"),()=>start(c,false)]]:[])],
      c.out?ui("Отмена", "Cancel"):ui("Отклонить", "Decline"));
  }
  async function start(c,video) {
    if(active!==c) return;
    phase(c,"permission",45000);
    c.ui.show(video ? ui("Разрешите доступ к микрофону и камере", "Allow microphone and camera access")
                    : ui("Разрешите доступ к микрофону", "Allow microphone access"),[]);
    try {
      const stream=await navigator.mediaDevices.getUserMedia({audio:true,video});
      if(active!==c) return stopTracks(stream);
      c.stream=stream;
      c.camera=stream.getVideoTracks()[0];
      c.mic=stream.getAudioTracks()[0];
      c.mic.onended=()=>finish(c,ui("Микрофон отключён", "Microphone disconnected"));
      if(c.camera) preview(c,c.camera);
      c.ui.info.hidden=true;
      if(c.out){
        phase(c,"dialing",60000);
        c.ui.show(ui("Ждём ответа", "Waiting for an answer"),[]);
        tx(c,"ring",{video});
      } else {
        phase(c,"answering",30000);
        c.ui.show(ui("Соединяемся…", "Connecting…"),[]);
        tx(c,"accept",{token:c.token});
      }
    } catch { finish(c,ui("Проверьте доступ к микрофону и камере", "Check microphone and camera permissions")); }
  }
  function preview(c,track) {
    c.ui.local.srcObject=track?new MediaStream([track]):null;
    c.ui.local.hidden=!track;
  }
  async function share(c,b) {
    if(active!==c || b.disabled) return;
    b.disabled=true;
    try {
      if(c.share){
        c.share.stop();
        c.share=null;
        if(c.camera){
          c.camera.enabled=c.cameraEnabled;
          c.cameraButton.disabled=false;
        }
        await c.videoSender.replaceTrack(c.camera??null);
        preview(c,c.camera);
        b.textContent=ui("Показать экран", "Share screen");
      } else {
        const stream=await navigator.mediaDevices.getDisplayMedia({video:true,audio:false});
        if(active!==c) return stopTracks(stream);
        const track=c.share=stream.getVideoTracks()[0];
        await c.videoSender.replaceTrack(track);
        if(active!==c) return;
        if(c.camera){
          c.cameraEnabled=c.camera.enabled;
          c.camera.enabled=false;
          c.cameraButton.disabled=true;
        }
        track.onended=()=>{if(c.share===track)void share(c,b);};
        preview(c,track);
        c.ui.info.hidden=true;
        b.textContent=ui("Остановить показ", "Stop sharing");
      }
    } catch {
      if(c.share){c.share.stop();c.share=null;}
      c.ui.info.hidden=false;
      c.ui.info.textContent=ui("Показ экрана недоступен или отменён.", "Screen sharing is unavailable or cancelled.");
    } finally {
      b.disabled=false;
      if(c.share?.readyState==="ended" && active===c) void share(c,b);
    }
  }
  function connected(c) {
    phase(c,"connected");
    c.ui.show(ui("В звонке · напрямую", "In call · Direct"),[]);
    c.ui.audio.play().catch(()=>{
      if(active!==c) return;
      const resume=c.ui.button(ui("Включить звук", "Enable sound"),()=>{
        c.ui.audio.play().then(()=>resume.remove()).catch(()=>{});
      });
    });
    const toggle=(track,on,off)=>{
      const b=c.ui.button(off,()=>{
        track.enabled=!track.enabled;
        b.textContent=track.enabled?off:on;
      });
      return b;
    };
    toggle(c.mic,ui("Включить микрофон", "Unmute microphone"),ui("Выключить микрофон", "Mute microphone"));
    if(c.camera) c.cameraButton=toggle(c.camera,ui("Включить камеру", "Turn camera on"),ui("Выключить камеру", "Turn camera off"));
    if(navigator.mediaDevices.getDisplayMedia){
      const b=c.ui.button(ui("Показать экран", "Share screen"),()=>share(c,b));
    }
  }
  async function negotiate(c,sdp) {
    if(active!==c) return;
    phase(c,"connecting",30000);
    c.ui.show(ui("Соединяемся…", "Connecting…"),[]);
    const pc=c.pc=new RTCPeerConnection({iceServers:[],bundlePolicy:"max-bundle"});
    pc.ontrack=({track})=>{
      if(active!==c) return;
      if(track.kind==="audio"){
        c.ui.audio.srcObject=new MediaStream([track]);
      } else if(track.kind==="video"){
        c.ui.remote.srcObject=new MediaStream([track]);
        track.onunmute=()=>c.ui.remote.hidden=false;
        track.onmute=()=>c.ui.remote.hidden=true;
      }
    };
    pc.onconnectionstatechange=()=>{
      if(active!==c) return;
      clearTimeout(c.lost);
      if(pc.connectionState==="connected" && c.phase!=="connected") connected(c);
      if(pc.connectionState==="failed") finish(c,ui("Прямое соединение недоступно", "Direct connection unavailable"));
      if(pc.connectionState==="disconnected") c.lost=setTimeout(()=>finish(c,ui("Соединение прервано", "Connection lost")),10000);
    };
    if(c.out){
      pc.addTransceiver(c.mic,{direction:"sendrecv"});
      c.videoSender=pc.addTransceiver(c.camera??"video",{direction:"sendrecv"}).sender;
    } else {
      await pc.setRemoteDescription({type:"offer",sdp});
      const transceivers=pc.getTransceivers();
      if(transceivers.length!==2) throw Error("media");
      for(const t of transceivers){
        const audio=t.receiver.track.kind==="audio";
        if(!audio) c.videoSender=t.sender;
        await t.sender.replaceTrack(audio?c.mic:c.camera??null);
        t.direction="sendrecv";
      }
      if(!c.videoSender) throw Error("video");
    }
    await pc.setLocalDescription();
    // Batch candidates with the signed-in dialog's encrypted description.
    if(pc.iceGatheringState!=="complete") await new Promise(resolve=>{
      const timer=setTimeout(resolve,3000);
      pc.onicegatheringstatechange=()=>{
        if(pc.iceGatheringState==="complete"){clearTimeout(timer);resolve();}
      };
    });
    if(active!==c) return;
    for(const part of splitSdp(pc.localDescription.sdp))
      tx(c,pc.localDescription.type,{token:c.token,...part});
  }
  function receive(peer,m) {
    // A route check must never occupy the call slot, show a dialog or
    // become a call when a delayed "live" arrives.
    if(m.k==="ring" && m.probe===true){
      if(!active) send(peer,{v:1,id:m.id,k:"check",token:crypto.randomUUID()});
      return;
    }
    if(!active && m.k==="ring"){
      const c=active={peer,id:m.id,video:m.video,token:crypto.randomUUID(),assemble:assemble()};
      phase(c,"checking",10000);
      tx(c,"check",{token:c.token});
      return;
    }
    const c=active;
    if(!c || c.id!==m.id || c.peer!==peer) return;
    const failed=()=>finish(c,ui("Не удалось установить прямое соединение", "Could not establish a direct connection"));
    if(m.k==="end"){
      if(!m.token || m.token===c.token || (c.phase==="dialing" && c.tokens.has(m.token)))
        finish(c,null,false);
      return;
    }
    if(!c.out && m.k==="offer" && c.token!==m.token &&
       ["checking","ringing","permission","answering"].includes(c.phase)){
      return finish(c,null,false);
    }
    if(c.phase==="dialing" && m.k==="check"){
      if(c.tokens.size<8){c.tokens.add(m.token);tx(c,"live",{token:m.token});}
      return;
    }
    if(c.phase==="dialing" && m.k==="accept" && c.tokens.has(m.token)){
      c.token=m.token;
      negotiate(c).catch(failed);
      return;
    }
    if(c.token!==m.token) return;
    if(c.phase==="checking" && m.k==="live"){
      phase(c,"ringing",45000);
      prompt(c);
      return;
    }
    if(!(c.out && c.phase==="connecting" && m.k==="answer") &&
       !(!c.out && c.phase==="answering" && m.k==="offer")) return;
    try {
      const sdp=c.assemble(m);
      if(!sdp) return;
      if(c.out) c.pc.setRemoteDescription({type:"answer",sdp}).catch(failed);
      else negotiate(c,sdp).catch(failed);
    } catch {failed();}
  }
  // Send the end frame while the previous conversation is still selected.
  // A transport failure or logout instead resets locally without new traffic.
  function leave() {
    if(active) finish(active);
  }
  // Native hosts check freshness before constructing a WebView. This entry
  // is local-only and cannot be selected by a wire command.
  function resumeIncoming(peer,id,video,token) {
    if(active) return;
    const c=active={peer,id,video,token,assemble:assemble()};
    phase(c,"ringing",45000);
    prompt(c);
  }
  return {reset,leave,receive,resumeIncoming,dial(peer,video){
    if(active) return;
    const c=active={peer,id:crypto.randomUUID(),video,out:true,tokens:new Set(),assemble:assemble()};
    phase(c,"prompt",60000);
    prompt(c);
  }};
}
