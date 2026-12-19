// One login, across socket replacements. Keep only handles to committed
// messages: a retry must reload the original chat and recheck its recipient.
export function directRetries(clock = () => performance.now()) {
  const entries = new Map();
  const delays = [5000, 15000, 45000];
  return {
    get size() { return entries.size; },
    has(id) { return entries.has(id); },
    track(peer, id) {
      if (entries.has(id)) return;
      if (entries.size >= 128) entries.delete(entries.keys().next().value);
      const now = clock();
      entries.set(id, {peer, id, due:now+(id.startsWith("request:") ? 3000 : delays[0]), expires:now+120000, attempts:0});
    },
    cancelPeer(peer) {
      for (const [id, entry] of entries)
        if (entry.peer === peer) entries.delete(id);
    },
    reconcile(peer, chat) {
      for (const [id, entry] of entries)
        if (entry.peer === peer && !chat.pendingDelivery(id)) entries.delete(id);
    },
    next(expired) {
      const now = clock();
      let next;
      for (const [id, entry] of entries) {
        if (now >= entry.expires) {
          entries.delete(id);
          expired?.(entry);
        } else if (now >= entry.due && (!next || entry.due < next.due)) next = entry;
      }
      // A pending lookup must not starve other peers. Keep insertion order
      // for eviction and defer only this entry until its lookup completes.
      if (next) next.due = now + 1000;
      return next;
    },
    current(entry) {
      return entries.get(entry.id) === entry && clock() < entry.expires;
    },
    claim(entry) {
      if (!this.current(entry) || entry.attempts >= delays.length) return false;
      if (++entry.attempts === delays.length) entry.due = entry.expires;
      else entry.due = clock() + delays[entry.attempts];
      return true;
    },
  };
}
