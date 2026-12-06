# Bounded ordinary clipboard feedback

Chat copy actions awaited native clipboard writes without handling an
exception; the selected-message action also cleared selection before its
mounted check. Markdown links and code reported success before the
platform call had returned. A diagnostic copy could likewise throw or
wait indefinitely at the clipboard, losing the support report workflow.

A common ordinary-copy helper waits at most five seconds for confirmation
and records a sanitized failure in the existing journal. It reports
uncertainty rather than claiming that a timed-out native write certainly
failed (a native operation may finish later). Feedback is suppressed for
a disposed route or a retired identity when the caller owns a lease.

Chat copies preserve selection on failure and remove only the copied text
rows on success, not files or rows selected during the native call.
The helper is also used for markdown copies, diagnostic reports, contact
invites and public identity details, peer/route share links, public SSH
keys, theme sharing and Space join links. The route-share dialog retains
its inline failure notice. No credential lifetime/policy was changed;
credential and share-creation paths with separate semantics remain out of
this change.

Validation: all 150 focused tests passed. New widget tests exercise a
rejected copy with successful retry, a late completion during a changed
selection and after chat disposal, an unresponsive diagnostic clipboard
and subsequent retry, delayed markdown-link failure, and invite copy
refusal. Existing diagnostic redaction/export, network/settings, contact
and chat tests passed. Static analysis of the library and changed tests
is clean. No stand instances, installations or release.
