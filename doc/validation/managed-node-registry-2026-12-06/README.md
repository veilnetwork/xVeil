# Managed-node registry and manual discovery warning (2026-12-06)

The Windows/macOS DirectStand identities intentionally used manual discovery
and private stand relays, not public discovery. The earlier fix
`93dd37d26` prevents the no-route startup dialog from appearing over a live
overlay connection, and retires it if a session arrives.

A related independent issue was found during the follow-up: the node registry
previously returned an empty list on read errors and accepted a partially
decoded registry as an editable snapshot. A later write could drop existing
records. The startup prompt and network status also treated missing counts
as zero.

Changes:
- A missing setting is an empty registry; a failed or malformed read is an
  error, with an explicit retry in the managed-node screen. Pending and
  failed reads cannot be used as the basis for mutations.
- Serialization waits for the current build's loaded list, and verifies
  storage/build ownership before persistence and publication.
- No-route claims require known zero managed and configured peer counts;
  a failed or timed-out registry read does not trigger the re-offer.
- The re-offer follows the identity/storage that produced it. Stale dialogs
  retire; accepting writes only to that open space, never to a fallback
  profile preference.

Validation: 139 passing Flutter tests across managed registry read failures,
record updates, identity switching, managed nodes UI, bundled seed choice
and network reach status. Includes a gated initial read, failed read and
retry, malformed list preservation, prompt timeout/error, and active storage
replacement while the dialog is open. This was a local source/test cycle;
no new stand instances, platform packaging or release.
