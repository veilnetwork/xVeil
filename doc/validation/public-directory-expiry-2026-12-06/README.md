# Public directory capability lifetime

The directory refreshed its signed pointer independently of its folder
capability's lifetime. It could keep advertising an unusable link indefinitely.
During restart, the folder registry prunes expired shares before publication
state is restored; an ordinary revoke then refuses an unknown ID and leaves
the directory's durable withdrawal or replacement cleanup pending.

Changes:
- A known folder expiry caps the signed carrier lifetime. Expired links
  are excluded during resolution, even for older carriers with longer TTLs.
- An expired current or pending directory enters the existing durable
  withdrawal path, rather than being announced again. A new expired
  candidate is rejected. Unknown legacy link formats do not establish
  an expiry or prove revocation.
- Directory-owned references use a separate, local withdrawal operation:
  after a validated registry restore, it can record a durable tombstone
  for a previously stored folder ID whose active row has been pruned.
  Ordinary revocation of an unknown share remains a refusal. Neither
  expiry nor absence is substituted for a confirmed tombstone.

Regressions cover the capped carrier TTL, timer/manual refresh, an expired
pending intent restored after restart with refused revocation, a legacy
carrier with a longer TTL, and a pruned folder revoked durably before a
clock correction and stale registry restoration.

Validation (local fixtures, no platform packaging or release):
- 167 Flutter tests passed across public directory, capability service,
  cloud storage screen and localization key reachability.
- Flutter analyzer: no issues in lib and the three affected test files.
