# Distinguish a confirmed withdrawal from cleanup

After a local share's withdrawal event was stored, the old registry and
scrub operations could still throw. The UI reported failure even though
the link was already withdrawn locally; retry then returned false
because the active row was gone. The public directory could remain stuck
with a reference to an already-withdrawn share.

Changes:
- Report confirmed local withdrawal separately from pending registry or
  file-record cleanup. The existing boolean API means the withdrawal is
  confirmed, not that every cleanup or remote delivery has completed.
- Apply the same local row retirement after a confirmed local or incoming
  withdrawal. Repeated revoke of a known durable withdrawal is
  idempotent, including after an uncertain response has been read back.
- Retry dirty registry writes and pending local file scrub; do not attempt
  the scrub while the obsolete file registry remains unwritten. Journal
  storage failures. A stale withdrawn file row encountered on startup also
  requests cleanup. This tracks cleanup during the service lifetime; it
  does not promise secure erasure or persist a new scrub-intent marker after
  the obsolete registry itself has already been removed.
- File/folder UI and diagnostic actions report local withdrawal and
  cleanup pending distinctly.
- Journal failed endpoint retirement and reserve its slot for the rest of
  the service lifetime instead of treating a failed native close as proof
  that the slot is free. Always attempt endpoint close even if draining
  fails. Normal asynchronous withdrawal still need not wait for network
  descriptor retirement.

Validation: 232 passing tests across capability service, folder host,
cloud UI, codec, archive round trips, public directory and localization.
Five new service tests cover file/folder registry refusal, file scrub
refusal, idempotent recovery of a lost withdrawal acknowledgement, and a
native-close fixture refusal with slot reservation. Two new widget tests
verify the successful-revoke and cleanup-pending messages coexist.
Repeated five-service-test run passed. Static analysis clean.

No new stand processes, installed-app changes, production network work,
native build or release. Follow-up: stage new file/folder registry creation
before exposing rows and handle uncertain creation acknowledgements so a
retry cannot lose an already committed link.
