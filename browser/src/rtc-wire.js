// Experimental browser transport, outside the native ordinal range. A native
// receiver must never ring for an offer it cannot carry over its media engine.
export const rtcKind = 0x5856;
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/;
export function parseRtc(text) {
  if(typeof text !== "string" || text.length>2750) return;
  let m;
  try { m=JSON.parse(text); } catch { return; }
  if(m?.v!==1 || typeof m.id!=="string" || !uuid.test(m.id)) return;
  const {id,k}=m;
  if(k==="ring" && typeof m.video==="boolean")
    return {id,k,video:m.video,...(m.probe===true?{probe:true}:{})};
  if(k==="end" && m.token===undefined) return {id,k};
  if(typeof m.token!=="string" || !uuid.test(m.token)) return;
  const {token}=m;
  if(["check","live","accept","end"].includes(k)) return {id,k,token};
  if(!["answer","offer"].includes(k) ||
    !Number.isInteger(m.total) || m.total<1 || m.total>12 ||
    !Number.isInteger(m.part) || m.part<0 || m.part>=m.total ||
    typeof m.data!=="string" || !/^[a-zA-Z0-9+/]{1,2400}={0,2}$/.test(m.data) ||
    m.data.length>2400 || m.data.length%4 ||
    (m.part<m.total-1 && (m.data.length!==2400 || m.data.includes("=")))) return;
  return {id,k,token,total:m.total,part:m.part,data:m.data};
}
export function splitSdp(sdp) {
  const data=btoa(sdp);
  if(!data.length || data.length>28800) throw Error("description size");
  const parts=data.match(/.{1,2400}/g);
  return parts.map((data,part)=>({data,part,total:parts.length}));
}
export function assemble() {
  let parts, done=false;
  return ({data,total,part})=>{
    if(done) return;
    parts??=Array(total).fill(null);
    if(parts.length!==total || (parts[part]!=null && parts[part]!==data))
      throw Error("inconsistent description");
    parts[part]=data;
    if(parts.includes(null)) return;
    done=true;
    const sdp=atob(parts.join(""));
    if(!sdp.startsWith("v=0\r\n") || !sdp.includes("a=fingerprint:sha-256 ") ||
       sdp.includes("m=application ") || !sdp.includes("m=audio ")) throw Error("description");
    return sdp;
  };
}
