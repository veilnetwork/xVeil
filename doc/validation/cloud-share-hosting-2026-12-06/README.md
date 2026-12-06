# Distinguish saved share metadata from local hosting readiness

A persisted share could be listed/copied as if it were ready even if its
local receive endpoint was absent, its stream had ended, or its stored
folder listing could not be sealed. Opening sharing also initiated
synchronous host-restore waits, and background reconciliation held the
metadata lane while registering endpoints.

Changes:
- Expose local hosting status separately from persistence/history and
  clipboard results: ready, pending, expired, or stored folder listing
  needs refresh. Ready refers to the local handler, not a guarantee of
  remote reachability or content presence elsewhere.
- Show status warnings in private file/folder share actions and after
  sharing or public directory pointer publication. Diagnostics expose
  the same state.
- Treat unexpected endpoint stream errors/end as loss of that host.
  Retire only the matching current host and keep the durable link;
  retry missing handlers with a coalesced delay/backoff. A refused
  retirement still reserves its slot. Intentional closures do not report
  a spurious stream failure.
- Ordinary settled-list lookups do not start or await network restore.
  Background own-device reconciliation commits metadata in its serialized
  lane, then performs network registration/retirement outside that lane.
  Revalidate row ownership after awaits before installing a host, so a
  concurrent withdrawal cannot resurrect it. Initial startup and explicit
  archive adoption retain their bounded restore semantics.
- An unacknowledged creation recovered from disk becomes visible without
  waiting for registration; a matching direct retry can attempt just its
  own host. Local-only background recovery uses the existing bounded
  per-endpoint restore gate.

Validation: 247 tests passed across capability service, folder host,
cloud UI, codec, archive round trips, public directory and localization;
static analysis clean. Five new service tests cover file stream error
and folder stream end, a gated rehost with a prompt metadata lookup,
local and own-device sync registration while withdrawal proceeds, and
expiration state. Existing unsealable-folder regression now checks
needs-refresh before repair and ready afterward. Two new widget tests
check hosting-pending warnings without duplicate creation.

No installed-app changes, native builds, external network or release.
Follow-up: review public-directory publication/withdrawal persistence
and recovery independently of local bearer-link creation.
