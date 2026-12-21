/// The two scripts are packaged Flutter assets. No remote markup, peer names,
/// signaling payloads or credentials are interpolated into the document.
String browserCallPage(String wire, String calls, {String locale = 'ru'}) {
  final language = locale.startsWith('en') ? 'en' : 'ru';
  const dependency = 'import { assemble, splitSdp } from "./rtc-wire.js";';
  if (!calls.startsWith(dependency)) throw StateError('WebRTC asset mismatch');
  return '''
<!doctype html>
<html lang="$language"><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'nonce-xveil'; style-src 'unsafe-inline'; media-src blob:;
 base-uri 'none'; form-action 'none'">
<style>
body,dialog { background:#10171e; color:#f3f6fa; font:16px system-ui; text-align:center }
body { margin:0 }
dialog { border:0; width:min(94vw,700px); max-height:95dvh; padding:12px; box-sizing:border-box }
dialog::backdrop { background:#10171e }
small,code,p { color:#b6c6d9 }
code { display:block; font-size:12px; overflow-wrap:anywhere }
p { line-height:1.45 }
button { min-height:46px; border:0; border-radius:24px; padding:10px 18px; margin:4px; background:#81d5c9; color:#002823; font:inherit }
button.exit { background:#ffb4ab; color:#53110d }
video { width:100%; max-height:44vh; object-fit:contain }
video+video { max-height:16vh }
</style></head>
<body><script type="module" nonce="xveil">
$wire
${calls.substring(dependency.length)}
const post=value=>XVeilCall.postMessage(JSON.stringify(value));
let peer;
const engine=webCalls((target,m)=>{ if(target===peer) post(m); });
window.startCall=(target,video,id,token)=>{
  if(peer) return;
  peer=target;
  if(id) engine.resumeIncoming(peer,id,video,token);
  else engine.dial(peer,video);
  const observer=new MutationObserver(()=>{
    if(!document.querySelector("dialog")){
      observer.disconnect();
      post("closed");
    }
  });
  observer.observe(document.body,{childList:true});
};
window.deliverCall=text=>{
  const m=parseRtc(text);
  if(peer && m) engine.receive(peer,m);
};
window.leaveCall=()=>engine.leave();
window.stopCall=()=>engine.reset();
if(typeof HTMLDialogElement==="undefined" || !HTMLDialogElement.prototype.showModal ||
   !window.RTCPeerConnection || !navigator.mediaDevices?.getUserMedia || !crypto.randomUUID) post("unsupported");
else post("ready");
</script></body></html>''';
}
