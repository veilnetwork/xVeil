# Forwarding: preserve partial results and avoid duplicate retries

The chat forward action previously ignored the boolean result of remote
text submission and of local file references. It also ignored the absence
of a local text commit and excluded unavailable/unsupported files silently.
After the loop it always removed the selection, reported "Forwarded" and
navigated to the target.

The new forwarding operation records the source IDs whose destination
rows were retained, and separately counts unconfirmed network submissions.
An item that fails does not invalidate the outcomes of other items. A
file is still only a local copy-reference in Saved Messages; unavailable
files and mixed-selection files unsupported by a remote destination count
as not forwarded. Local file reference saves now expose the same committed
row callback as text, including when later journal publication fails.

The chat keeps unsaved items selected rather than re-forwarding already
retained items. It disables overlapping forward actions, reports partial
outcomes, bounds the preparation reads and only proceeds on the captured
chat/identity. The picker retires if the identity is no longer current.
Navigation to another chat requires a complete local result.

Validation: 56 passing focused tests across forwarding outcomes, the real
file-note store, expiry boundaries, chat consent/identity, and localized
strings. The widget regression exercises a retained but unconfirmed first
item and a refused second item, then retries only the second. A real
storage test covers a retained local file reference and failed post-commit
publication. Static analysis of the library and relevant tests is clean.
No installation, stand processes, dependency changes or release.
