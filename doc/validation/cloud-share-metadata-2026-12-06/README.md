# Preserve cloud share metadata on failed restore

The cloud capability startup used to interpret a failed file read or invalid
UTF-8 as an absent registry, silently skip malformed records, and save the
remaining (sometimes empty) list. The folder registry was only read after
file restoration and its writes; the event history was also decoded
leniently. A failed read of just one snapshot could therefore change durable
metadata and leave a partial view of the user's shared files and folders.

Changes:
- Read the primary metadata file strictly. An unreadable primary file whose
  file size or presence is still recorded is not a missing file. Only a
  genuinely absent primary can fall back to its legacy setting.
- Parse all three snapshots before restoring endpoints or saving anything.
  Malformed JSON, invalid registry records/links, duplicate registry IDs
  and inconsistent row fields report failure instead of silently dropping
  records. Decode errors omit the original metadata from diagnostics.
- A failure during this side-effect-free preflight can be retried on the same
  service after storage becomes readable. Do not automatically retry a
  failure after hosting has begun.
- Use the same strict event record reader for local archive export, preserve
  all already saved valid history (including histories above the creation
  limit), and make archive adoption await successful startup before entering
  the serialized change lane.
- Preserve normal expired-share retirement, legacy migration, and the
  existing behavior of retaining a valid share when its network host fails.

Validation: 185 passing tests across the capability service, cloud UI,
capability protocol and archive round trips. New local-storage regressions
cover invalid UTF-8, invalid JSON, non-list JSON, partially valid record lists
and read refusal for each of the three metadata files. The tests assert
unchanged bytes for every snapshot, no started endpoints, explicit read and
archive-adoption failure, and a successful retry after repair. Additional cases
cover legacy fallback, expired rows and preservation of an existing history
above the creation limit. Static analysis found no issues. No external
network, native builds, installed-app changes or releases.

Follow-up: publication and refresh persistence outcomes after a successful
preflight require a separate audit, including event-write refusal after a
file share's registry write and uncertain folder refresh commits.
