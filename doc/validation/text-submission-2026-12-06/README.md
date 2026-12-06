# Honest text submission outcomes

The GUI API and headless API adapters exposed the same message endpoint but
interpreted the messaging service's boolean differently: the GUI treated
false as an error (with a misleadingly narrow reason), while headless
discarded the result entirely. The link-sharing sheet also discarded it
and always closed with "Sent".

Both API hosts now use the same Flutter-free result adapter. It returns
success only for a confirmed transport submission/receipt, and separates
failure before storage from an unconfirmed submission after local storage
(including exceptions after the store callback). The existing API response
shape is unchanged.

The link sheet keeps the contacts stream active, bounds its initial load,
and distinguishes a read failure from a genuinely empty list. It checks
the current contact state again after the picker and guards both sheets
with the identity lease. It keeps the sheet open for an unsaved refusal;
for a saved but unconfirmed submission it closes with an explicit warning
to check the chat before resending. It also prevents overlapping sends
and scrolls the notice/actions on small screens.

Validation:
- Before these changes: static analysis of the entire Dart library clean;
  1,491 passing and 56 gated skipped tests in the 30 changed non-native
  test files since `d5cc0215a`, as of `78dc97ebc`. The folder-only fixture
  was the same build used in the prior full-suite run; its sources were
  unchanged. This was not a native SDK or physical-device qualification.
- After the changes: 119 passing focused tests for outcomes, contact read
  failure/stall, consent change during selection, identity retirement,
  API routing/identity, headless dependency separation and localization
  call sites. Final static analysis of the library and new test clean.

No release, device installation, seed changes, or stand instances.
