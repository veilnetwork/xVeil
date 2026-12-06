# Shared document A/B durability

Previously a failed current read could select the previous generation and
then a write could overwrite that only readable slot. An unreadable index
could become an editable empty index, while the pending marker hid read
failures. Invite/freeze cleanup could leave old files discoverable again.

Changes:
- Validate committed pointers and records, distinguish absent from
  unreadable, reject malformed encoding and document-ID mismatch.
  Keep the previous readable generation for **read-only** recovery.
  Validate current document and index before replacing the pending marker
  or writing either slot. Concurrent stores over the same open storage use
  one serialized write lane.
- Verify exact durable readback after an uncertain file or pointer write
  acknowledgment. Preserve previously readable slots on refusal.
- Honor a confirmed removal marker for invitations and quiescence freezes
  even if physical cleanup is refused. Retire residual files best-effort
  with a categorized error journal.
- Current-only mutation, ingress, compaction and live member hosting;
  readable previous versions remain available locally. Show recovery and
  retry in note, collection and file views; distinguish read failure in
  the document list, invitation list and permission sheet. Catch failed
  asynchronous reads rather than leaving an indefinite spinner.
- An unreadable current index also makes document views read-only; the
  next successful read restores normal editing.

Validation:
- 259 passing Flutter tests in the shared-document, cloud-storage,
  capability, public-directory, admission, localization and app suites.
- Added tests for refused active slot and index, preserved predecessor,
  malformed pending marker, concurrent store index updates, lost write
  acknowledgments, cleanup failure after removal, read-only service
  recovery and UI retry.
- Analyzer: no issues in lib and affected tests.
- This validation uses local synthetic data and no deployment or release.
