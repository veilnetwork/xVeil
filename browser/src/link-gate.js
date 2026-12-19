// A response to an older lookup cannot authorize actions queued after it.
// Do not await a response inside the socket's serial receive queue.
export function linkGate(request, abort) {
  let pending = null, waiting = [], closed = false;
  function check() {
    if (closed || pending) return;
    pending = waiting;
    waiting = [];
    request();
  }
  return {
    check,
    enqueue(action, cancel) {
      if (closed) return cancel?.();
      if (waiting.length >= 16) {
        cancel?.();
        return abort();
      }
      waiting.push({action,cancel});
      check();
    },
    async verified() {
      const ready = pending;
      pending = null;
      for (const {action,cancel} of ready ?? []) {
        if (closed) { cancel?.(); continue; }
        await action();
      }
      // A new check marks the link pending in WASM. Do not mask the
      // authorization just obtained for this batch.
      if (waiting.length) check();
    },
    close() {
      closed = true;
      const abandoned = [...(pending ?? []), ...waiting];
      pending = null;
      waiting = [];
      for (const {cancel} of abandoned) cancel?.();
    },
  };
}

// Start the recipient checks together. Waiting for replies inside a socket
// callback would stop that same queue from receiving them.
export function checkRecipients(gates, submit, refuse) {
  let left = gates.length;
  if (!left) return submit();
  function cancel() {
    if (!left) return;
    left = 0;
    refuse();
  }
  for (const gate of gates) {
    if (!left) break;
    gate.enqueue(() => {
      if (left && --left === 0) return submit();
    }, cancel);
  }
}
