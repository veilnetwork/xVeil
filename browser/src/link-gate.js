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
    enqueue(action) {
      if (closed) return;
      if (waiting.length >= 16) return abort();
      waiting.push(action);
      check();
    },
    async verified() {
      const ready = pending;
      pending = null;
      if (waiting.length) check();
      for (const action of ready ?? []) {
        if (closed) return;
        await action();
      }
    },
    close() {
      closed = true;
      pending = null;
      waiting = [];
    },
  };
}
