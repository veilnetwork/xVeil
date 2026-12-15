// WireEnvelope v1 subset. Scoped to one verified target and one connection.
// No delivery ACK until an inbox can be committed durably.
const uuid = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/;
const encoder = new TextEncoder();
const decoder = new TextDecoder("utf-8", {fatal:true});

export function conversation(peer, send, notify) {
  let pending, invitation, accepted = false;
  const seen = new Set();
  function write(frame) {
    const bytes = encoder.encode(JSON.stringify(frame));
    if (bytes.length > 4096 || !send(peer, bytes)) return false;
    return true;
  }
  return {
    action(target, action, body) {
      if (target !== peer) return false;
      const i = crypto.randomUUID();
      const s = Date.now();
      if (action === "request" && !accepted && !invitation) {
        const cr = pending ?? crypto.randomUUID();
        if (!write({t:0,b:"",cr,i,s,fid:"request:"+i})) return false;
        pending = cr;
        notify("chat:waiting");
      } else if (action === "accept" && !accepted && invitation) {
        if (!write({t:1,b:"",cr:invitation,fid:"accept:"+peer+":"+i})) return false;
        accepted = true;
        notify("chat:ready");
      } else if (action === "message" && accepted && typeof body === "string" &&
                 body.trim() && !body.trim().startsWith("xveil:space-recommendation:v1:")) {
        if (!write({t:2,b:body.trim(),i,s})) return false;
        notify("chat:out:"+body.trim());
      } else return false;
      return true;
    },
    receive(bytes) {
      let m;
      try { m = JSON.parse(decoder.decode(bytes)); } catch { return; }
      if (typeof m?.b !== "string") return;
      if (m.t === 1 && pending && !accepted && pending === m.cr) {
        accepted = true;
        notify("chat:ready");
      } else if (m.t === 0 && !accepted && !invitation &&
                 typeof m.cr === "string" && uuid.test(m.cr)) {
        invitation = m.cr;
        notify("chat:invite");
      } else if (m.t === 2 && accepted && typeof m.i === "string" && m.i.length &&
                 m.i.length <= 256 && !seen.has(m.i) && m.b.trim()) {
        seen.add(m.i);
        if (seen.size > 512) seen.delete(seen.values().next().value);
        notify("chat:in:"+m.b);
      }
    },
  };
}
