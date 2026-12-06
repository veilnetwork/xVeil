# Cloud share action results

The folder UI read the synchronous share list before awaiting registry
restoration. It also announced a refreshed folder when its listing was
missing or refresh returned false. The file UI ignored the boolean revoke
result. Both creation flows interpreted a failure of the subsequent
clipboard write as if the share itself had not been created.

The folder flow awaits the service's restore before reading the list.
A failed/timed-out lookup does not initiate a new share. A refresh requires
a live folder and successful service result; an empty listing is still
a valid update. File and folder revoke outcomes are explicitly checked.
The notice is specific to the operation that failed. A successfully
created link whose clipboard write is unconfirmed remains available to
copy or revoke in the existing-share dialog; no duplicate creation is
needed. Clipboard actions use the bounded ordinary-copy helper.

Both kinds of share action are owned by their original service instances;
the file tile also checks its captured row/revision. The existing-share
dialog retires when its services are replaced. This is UI-level handling,
not a change to the capability protocol or publication durability.

Validation: 98 passing tests for cloud UI, capability service/protocol and
localization. New widget tests cover a gated restore with an existing
share, declined/successful refresh of an empty listing, declined and
successful file revoke, clipboard refusal and retry for new file/folder
links, lookup refusal, and retirement of an existing-share dialog. Static
analysis clean. Tests used local fake share responses and real in-memory
cloud storage, without external network or installed builds.

Follow-up audit: the service's metadata restore still has lenient parse
and rewrite paths. Its malformed/unreadable registry handling must be
verified separately; the UI lookup-refusal test does not establish that
all such service errors are propagated.
