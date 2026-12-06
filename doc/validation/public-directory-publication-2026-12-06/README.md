# Durable replacement of a public directory

The previous implementation published over the network before storing
the new directory, then discarded the previous link's revocation result.
A local write refusal after publication could lose track of either the
new public link or the old link that still needed to be withdrawn.

Changes:
- Persist the candidate and the previous share/folder references before
  publishing. Keep publication pending until network send and local
  confirmation both succeed. A verified intent refusal does not send.
  An unconfirmed outcome retains the candidate for retry.
- The publication result distinguishes rejected, accepted/pending, and
  confirmed publication with possible old-link cleanup pending. UI and
  diagnostic callers do not revoke an accepted candidate on a pending
  result. In-process final-setting retry does not repeat an acknowledged,
  unexpired network send solely because local confirmation was refused.
- Keep the old share reference durable until its withdrawal and the
  cleanup setting write are confirmed. Replacements cannot displace an
  unresolved retirement; folder deletion protects both tracked folders.
  Cancelling a pending publication withdraws both managed links.
- Restart resumes the stored publication or retirement intent. Periodic
  retry does not refresh the old pointer once a replacement is pending.
  Pending cleanup retries separately from the normal pointer refresh
  interval. Publication UI also checks captured identity ownership after
  awaits and indicates pending publication/cleanup explicitly.

Validation: 163 passing tests across public directory, capability service,
cloud UI and localization reachability. Four new service tests cover
verified refused intent, refused final confirmation and restart, refused
retirement and prevention of a subsequent replacement, and cancelling a
network-refused pending publication. A widget test verifies a retained
pending share is neither revoked nor reported as published. Static
analysis clean. No installed-app changes, external network, native builds
or release.

Follow-up: confirm expiry handling for already-pruned old shares and
provider/UI refresh when directory availability changes. The existing
setting size bound and wire protocol remain unchanged.
