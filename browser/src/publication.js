// One authenticated login, including changes of transport for the pinned node.
// Keep consent in memory only. Every attempt goes through session.publish,
// which rechecks linked-device authority before constructing any records.
export function publicationSession() {
  let active, consent = false, pending = false, rotated = false;
  function submit() {
    if (!active || !consent || pending) return;
    pending = true;
    active.publish();
  }
  return {
    connect(session) {
      active = session;
      pending = rotated = false;
      submit();
    },
    disconnect(session) {
      if (session === active) active = undefined;
    },
    request() {
      consent = true;
      submit();
    },
    rotate() {
      if (pending) rotated = true;
      else submit();
    },
    finish(session, confirmed) {
      if (session !== active || !pending) return false;
      pending = false;
      if (rotated) {
        rotated = false;
        submit();
        return false;
      }
      session.notify(confirmed ? "published" : "unconfirmed");
      return confirmed;
    },
  };
}
