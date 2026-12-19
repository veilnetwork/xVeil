// Memory only, scoped to one unlocked profile. Carry IDs across connections,
// never keys, chat objects, the saved address book or unverified packet IDs.
export function resumeChats(clock = () => performance.now()) {
  const waiting = new Map();
  return {
    get size() { return waiting.size; },
    disconnected(dialogs, capacity) {
      // Prefer recently active conversations over unfinished older lookups.
      for (const [peer, {chat}] of dialogs) {
        if (!chat.accepted) continue;
        waiting.delete(peer);
        waiting.set(peer, {attempts:0, due:0});
      }
      while (waiting.size > capacity) waiting.delete(waiting.keys().next().value);
    },
    verified(peer) { waiting.delete(peer); },
    next(available, selected, cooldown, pending = "") {
      if (!available) {
        waiting.clear();
        return;
      }
      const now = clock();
      // Sender IDs on unopened packets are unverified. They may change the
      // order of previously authorized lookups, never their membership.
      const arriving = new Set(pending.split(","));
      let first;
      for (const [peer, item] of waiting) {
        if (peer === selected) {
          // The UI owns its selection and any error it needs to display.
          waiting.delete(peer);
          continue;
        }
        if (now < item.due || now < (cooldown.get(peer) ?? 0)) continue;
        if (arriving.has(peer)) return peer;
        first ??= peer;
      }
      return first;
    },
    failed(peer) {
      const item = waiting.get(peer);
      if (!item) return;
      // Only count completed failures. A new selection can preempt this
      // lookup at any time without consuming one of its attempts.
      if (++item.attempts >= 3) waiting.delete(peer);
      else item.due = clock() + (item.attempts === 1 ? 5000 : 15000);
    },
  };
}
