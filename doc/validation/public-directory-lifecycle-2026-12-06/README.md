# Public directory session lifetime and menu state

Published directory restoration was only requested by the cloud screen's
initialization callback. A user could restart the app and stay in chats
until the existing DHT pointer expired. Opening the cloud screen before
the signer became available also skipped restoration; the menu then used
the service's default empty state as if it were a loaded snapshot.

Changes:
- The application session bridge subscribes to directory status, starting
  restoration and periodic refresh independently of navigation. The service
  admits only an active session, a settled matching signer, open storage,
  and the capability service. Its close is registered with session teardown.
- The status stream subscribes before restore, reports the actual restored
  state only once available, and updates after subsequent writes, withdrawals
  and retirement. Read errors remain errors, with a retry action in the
  folder menu, rather than exposing an editable empty directory.
- A late signer/service and background changes are reflected in folder
  actions. A stale unpublish menu targets the original folder, not whatever
  directory may currently be published; changed identity/service invalidates
  its action. Publication avoids creating a duplicate share if it already
  became current, and rechecks withdrawal state after pending work.

Validation:
- 196 passing targeted Flutter tests across directory and capability
  services, cloud UI, session admission, app smoke and localization keys.
- 68 passing tests in the final UI/admission rerun, including the additional
  app-root startup test with no cloud navigation, late provider restoration,
  read refusal and retry, status changes, and stale unpublish selection.
- Flutter analyzer reported no issues.
- Local fixtures only; no device build, release or deployment.
