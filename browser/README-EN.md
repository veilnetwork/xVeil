# xVeil Web · Your first conversation

[Open xVeil Web](https://veilnetwork.github.io/xVeil/app/?lang=en)

Use a **test identity**. Do not enter a recovery certificate or link your
primary profile on the shared GitHub Pages origin. Select **English** or **Русский** using the globe on the sign-in screen
or in **Menu** after signing in. The website and preview share this preference
when browser storage is available.

## Sign in

1. Select **Create identity**. Enter a password of at
   least 12 characters twice and press **Create and sign in**.
   Keep the tab open until creation finishes.
2. On subsequent visits, select **Sign in**. To use an existing test
   identity from the installed app, select **Link device**.
3. Keep the default network settings. The browser discovers a production node
   from signed announcements. Nostr relays see your IP address and the selected
   node receives your device ID.

## Send the first message

1. Both participants open **Chats** and select **Prepare identity for messaging**. Review what will be shared before confirming
   publication of the public keys.
2. Select **Copy invitation** and exchange invitations.
   Paste the other person's invitation under **New chat**.
   Press **Check contact key**.
3. One person selects **Request chat**. The other selects
   **Accept chat request**. Enter a message
   and press **Send**. Confirm receipt on the other device.

## If you cannot start a chat

A network check tests connectivity only. Return to the identity screen and sign
in. To resume a conversation, check the contact ID again. The browser keeps
the last 100 messages locally. Clearing site data can remove the local profile.
The **Cloud** tab requires linking and syncing with the installed app.

Use **Custom network** only for a private setup. Ask the node owner
for the WSS address and verify the full node ID through a separate trusted
channel. Public discovery requires no manual addresses.

## Link the browser to the app

1. In a separate browser profile without a saved key, choose **Link device**. Enter the test identity ID, paste its invitation or scan its identity QR code.
2. In the installed app, open **My devices → Link new device → Scan**.
   Scan the browser code and confirm the new device. Complete the exchange within 30 minutes.
3. In the browser select **Scan response** or paste the response.
   Set a password of at least 12 characters, confirm linking and follow the remaining
   prompts on both devices. Publish this device's key after signing in.

## Features and limits

| Task | How to proceed |
| --- | --- |
| Files and cloud | Keep both devices online. The browser can send files up to 16 MiB each. Use the installed app for larger files. |
| Chat archive | Export an encrypted archive without identity keys in the app. In the linked browser, open the chat and select **From archive**. The archive limit is 32 MiB. |
| Collaboration | Open **Shared documents** in an accepted chat. Create a note, task list or calendar. Set permissions and wait for delivery confirmation. |
| Communities | If an owner shared community details, look for **Contact’s communities** in your chat with the owner. |
| Media | Open **Chat media**. For large attachments, select **Download** in the conversation first. |

## Calls

Both participants open the chat. In the browser select **Call** or
**Video**. In the updated Android, macOS or iOS app tap the phone icon and
choose **Audio call** or **Video call**. The app checks for an open web chat
and starts a native call if the web client does not reply.
The system WebView must support WebRTC and the contact must have P2P
permission. To receive a call in the app, allow direct calls for that identity.

Audio and video travel directly over WebRTC. Your contact may learn your network
address. This mode is unavailable with anonymous routing. NAT can prevent a direct
connection. Keep the chat open for the duration of the call.

## Network settings

Manual settings are only needed for a custom network. Open Network settings,
enable Custom network, then return to identity selection after testing.
The defaults are sufficient for public access.

Without a node ID the client only checks reachability with OVL1 HELLO.
To authenticate a node, obtain its full 64-digit ID from the operator over
an independent channel. Enter an address manually or discover it via Nostr.
The browser compares the ID with the hash of the Ed25519 public key, checks
the signature on the ephemeral X25519 key and verifies key confirmation.
Success requires a KeepaliveAck decrypted with the inbound key. A failed
ID check ends the test without falling back to a weaker mode.

A signed-out test generates a disposable key pair per address. Check connection
closes the socket afterwards. If WSS fails to open, check the address and
tunnel availability. If WSS opens but the node stays silent, check both
directions of the tunnel. The browser has yet to receive data to check the ID.
If some data arrives but the exchange remains incomplete after eight seconds,
the browser reports a handshake timeout. Try a different network or node
address. Authentication failures appear separately.

After sign-in the browser requests a keepalive every 20 seconds. After
12 seconds without a response it closes the stalled connection and reconnects.
Background tabs can delay timers.

Signing in to a custom network requires at least one trusted node ID. Obtain
it independently from the operator. Automatic discovery accepts up to four
IDs in the Node ID field, one per line. The first takes priority. If its
tunnel fails, the browser checks the next node. After a disconnect it starts
with the next available ID and wraps around as necessary. If the disconnected
node has already changed address, the original order applies again. Explicit
revocation of a linked device ends sign-in.

If you have an independent WSS endpoint, use Manual WSS addresses. Enter
up to four distinct addresses, one per line. For a node with two routes,
the list could look like this.

```text
wss://seed.example.org/ws
wss://example.trycloudflare.com/ws
```

Replace these examples with addresses from the node operator. Both servers
must support WSS with browser-trusted certificates. Supply a shared ID for
one node. For multiple nodes supply one ID per address in matching order.
Repeat IDs for multiple routes to the same node. The browser validates the
whole list before connecting and skips unreachable routes. Only one address
is allowed for a test without an ID.

Manual mode disables fallback discovery by default. With Nostr fallback
enabled, the browser tries the supplied addresses first. Only if all fail
does it request announcements from public relays, which see the IP address.
It accepts only signed announcements for the specified IDs and checks the
ID on connection. Fallback requires an ID. Editing the addresses disables it.

When disconnected the form shows a reason and a suggested action. Custom
network settings distinguish empty discovery results from relay failure.
WSS errors distinguish failure to open, no initial response, a stalled
handshake and node verification failure. A timeout alone cannot locate
the break. Stop and edit settings cancels retries and unlocks the fields.

In custom mode Connect opens a diagnostic session without signing in.
The browser answers keepalives and requests another 20 seconds after
confirmation. It closes the connection after 12 seconds without a response.
On disconnect it repeats discovery and key exchange at intervals of 1–60
seconds. If the browser reports network recovery during a delay, xVeil
retries immediately. Manually stopped sessions remain closed. If the browser
reports being offline, xVeil displays that state after a failed connection
attempt. Reachable local nodes still work. In manual mode the next address
takes priority after a disconnect, wrapping around after the last.

If a node fails verification during recovery, the browser closes that socket
and retries with the same trusted ID or the next one. Messaging remains
disabled until authentication succeeds. On first sign-in with one ID and
automatic discovery the browser also checks fallback relays for a newer
signed address for that node. If verification fails and no addresses remain,
sign-in stops. A session close or rekey request from the node triggers a new
connection. A linked device rechecks access before going online. A disconnect
during verification triggers another attempt. If the response fails to
confirm authorization, the session ends. Disconnect cancels attempts and
closes sockets. Leaving the page also closes the connection. Background
tabs may suspend timers.

The client maintains a connection and publishes public keys on the selected
node. Session rekey requests trigger reconnection. Identity creation warns
about the time needed to mine production proof of work at 24 bits on one
thread. A Chrome benchmark measured 64,798 attempts/s versus 128,970 natively,
giving a mean near 259 seconds and p99 around 1,192 seconds. The WASM build
excludes `veil_crypto::pow`, whose `search_nonce` uses `std::thread`.
The mined nonce is authenticated with the record and checked again on open.

When creating an identity you can choose Ed25519 + Falcon-512 hybrid
signatures. The encrypted XVW4 profile stores this choice. Changing the
algorithm would change the address, so existing identities cannot switch.
The pure Rust `falcon-rs` implementation measured around 3 ms natively and
4.4–4.8 ms in WASM across seven runs, with some variation. This is a small
cost compared with proof of work. The native verifier reads
`[64 B ed][2 B length][padded Falcon]`. Interoperability testing revealed
that the safe API returns constant-time encoding, rejected by the native
verifier with `expected 752 bytes, got 809`. Native `verify_message` accepted
the 666-byte PADDED encoding.

For private network admission, `protocol/src/admission.rs` parses the
certificate blob and verifies the owner's signature via `verify_sig_raw`.
The user configures the owner through `Probe.set_admission`. A peer cannot
select the owner. The browser additionally checks that the certificate names
this specific peer, since the underlying verifier accepts any member of the
same network. WASM supports Ed25519 or hybrid owner keys. The pure Falcon
owner branch is excluded from WASM, so such networks require a native client
and return `UnsupportedOwnerAlgo` here. An unconfigured owner also causes
rejection. Full chat archives and live private-network exchanges remain
outside this preview. Do not transfer identity keys or recovery certificates
to it.

## Local identity test

Choose Create identity and set a new test password. One record is allowed
per origin. A Web Worker generates a random seed and veil-crypto derives
an Ed25519 key and identifier. The original XVW1 IndexedDB container stores
a salt, nonce and encrypted seed using Argon2id with 64 MiB, three passes,
one lane and XChaCha20-Poly1305. Mined profiles use XVW3 or XVW4. The worker
terminates after the local check.

## Linking a test xVeil identity

Use a separate browser profile without a saved key.

1. Choose Link device. Supply the full ID or invitation for your test
   identity from the primary device. You can scan its contact QR code instead.
2. On the primary device open My devices → Link new device → Scan.
   Scan the locally generated browser QR code or copy the browser code
   into the New device invitation field.
3. Confirm on the primary device. In the browser choose Scan response or
   paste the response if it is too large for QR or the camera is unavailable.
   Set a password of at least 12 characters. The camera starts only on demand.
   Frames are processed locally. The camera stops after reading, closing the
   scanner, leaving the page or one minute. For long responses choose Show
   QR sequence for browser on the primary device. Codes cycle and can also
   be advanced manually. Complete the series within two minutes of the first
   frame. The browser checks the checksum and fills the field. Confirm linking
   separately. The exchange allows up to 30 minutes. Manual v1 responses work.
   A v2 response requires an additional exchange with the primary device.
4. Sign in through a node with the updated identity document. Publish the
   encryption key for this device.
5. Send linking data from the primary device so the browser receives the
   signed group membership and available history.

The browser generates its own device key. The encrypted XVW5 container stores
the device key, signed identity document, device group ID, manifest hash
and source device ID if supplied during linking. The browser still opens
XVW2 containers, which lack device group verification data. Password
protection matches XVW1. The master key and recovery code stay outside
the browser. It checks signatures, identity ID and binding to its key.
Publishing from the browser leaves the shared document and device list intact.

A linked browser checks the document at the selected node on sign-in and
every 10 seconds. Before sending a message or publishing a device certificate
it fetches the document again and waits for a response. Automatic mailbox
key rotation follows the same rule. Revocation interrupts the connection.

When a verified document contains a master-signed revocation for this
browser, xVeil stores an encrypted revocation marker in IndexedDB. The
next sign-in checks it before network access. Other tabs in the same profile
check it during the next link verification. A damaged marker blocks sign-in
with a storage error. Node unavailability, a missing key or an invalid
signature cannot create a marker.

Background timers can be delayed. Before the browser learns of revocation
a node can return an older valid document. Restoring old site data can roll
back the local marker. Neither immediate revocation nor remote history
erasure is guaranteed.

### History from other devices

After XVW5 linking, the browser automatically receives device group
snapshots and updates. History from other devices lets you read text
messages without a new contact invitation. The browser matches the manifest
against the invitation, verifies signed membership and author signatures,
and applies edits and deletions. It encrypts stored history and verifies
it again after sign-in. A verified group removal hides history and blocks
replay of the previous snapshot.

The browser acknowledges history to the source device after storing all
verified entries. Unsupported events or keys can leave the transfer
unacknowledged even when readable messages appear. Acknowledging an
attachment reference does not imply the file has been downloaded.

For file references click the download icon beside the filename. The
device that sent the entry must be online and retain the file. The browser
requests one file at a time up to 16 MiB, checks its signed reference and
chunk hashes and passes it to browser downloads. It stays outside the direct
chat. A signed message deletion or device removal stops the download once
received. Copies already saved on disk remain.

When the invitation includes a source device ID, the browser forwards new
outgoing messages and attachment references to it after receiving membership.
For text and small files it waits for delivery confirmation. For large files
confirmation covers receipt of the descriptor. The contact can download the
file later. Confirmations arriving before membership are recorded in encrypted
chat history. After reloading, open the same chat to resume synchronization.
The browser avoids sending the message to the contact again.

To retrieve an attachment on the source device, keep the browser open on
the relevant chat. It checks the request signature and sends chunks while
the device has access and the file remains in browser history. The source
device verifies each chunk hash.

Signed copies stay in an encrypted queue until the source device acknowledges
them. After sign-in the browser verifies linking and retries automatically
even with the chat closed. The conversation list shows pending copy counts.
The queue holds up to 64 records totaling 128 KiB and shares the device
history storage quota. While full, new records wait in chat history.
Removing a device stops synchronization. Settings are local to each device.
The browser accepts up to 4,096 records within 1 MiB per snapshot including
previously saved entries. File import is available separately.

### Personal cloud

After XVW5 linking open Personal cloud. Once the browser verifies membership
you can create folders, upload files and replace content. Choose Replace file
from the file's ⋮ menu and confirm. The name and folder stay unchanged.
A newer version detected while you choose a file prevents replacement.

The same menu lets you rename or move a file without changing its content
or version number. After synchronization downloads use the new name even
when another device stores the file.

The folder ⋮ menu supports renaming, moving and deleting. Deletion applies
to all linked devices after synchronization. Files and subfolders move up
one level. Reopen the menu if the folder changed on another device.

The browser saves the encrypted file and signed update together. It retries
unacknowledged entries after sign-in. Acknowledgment means another device
received the reference. Keep the tab open while the other device downloads
the bytes. Clearing site data too early can destroy the only copy. Limits
are 16 MiB per file and 64 MiB total uploaded from the browser, subject
to browser quota.

Select the download icon beside an entry. For files absent locally, the
sending device must be online and retain the file. Notes, tasks and calendar
events also appear. You can download each available conflicting version of
a note separately.

#### Personal notes

Choose New note in the desired folder. Click the title to edit. The browser
checks the version before saving. If the note changed, copy your draft and
reopen it. For concurrent edits from multiple devices, the editor shows
each version separately and combines their text in one field. Edit the
result, then choose Merge and save.

Text must be nonempty and fit within 1 MiB of UTF-8. Merging opens up to
32 versions totaling 2 MiB. If a device holding a version is unavailable,
merging waits. Ending the session or reloading the tab discards unsaved edits.

#### Cloud media

Open Personal cloud → Cloud media. Photos, music and videos across folders
are sorted by modification date. Trash is excluded. Remote files carry the
From another device label. Selecting one requests it from a linked device
and verifies the contents before display. Both devices must be online.
Automatic advance to the next track applies only to local files. Closing
the player cancels loading and releases the temporary file URL.

#### Trash

In a file's ⋮ menu choose Move to trash. The browser verifies the content
and saves an encrypted recovery copy. If another device stores the file,
keep it online until download finishes. If fetching or saving the copy fails,
the browser withholds the deletion command.

After synchronization the file disappears from cloud storage on all devices.
Trash is at the cloud root only in the browser that deleted the file.
Restore returns it to the cloud or to the root if the original folder no
longer exists. The browser preserves newer versions from other devices.
Download a copy saves the older version to disk without changing cloud
storage. Delete permanently removes the trash copy. Existing disk downloads
remain intact.

Trash holds up to 256 files and shares the 64 MiB browser file limit.
Remove unnecessary copies to free space. Clearing site data also deletes
local trash.

### Importing conversations into a linked browser

1. Open Data transfer in the primary app. Save an encrypted archive without
   identity keys. Include files to download attachments in the browser.
2. In the linked browser open a direct chat, choose From archive, enter the
   archive password and select a file up to 32 MiB.
3. Search From archive by text or filename. Click the download icon to save
   an attachment to disk. A descriptor without content shows File missing
   from archive. The browser never asks the contact for missing data.
4. Reopen the same chat after signing in again. Imported messages and files
   persist in an encrypted browser copy. Another import replaces only that
   chat's previous copy. Remove archive copy from chat removes the browser
   copy and keeps the original file.

Reopen the original file if the local copy is damaged. Older copies contain
up to 100 messages. Import again to see the rest.

Processing is local. The browser checks password, file integrity and identity
ID. For attachments with manifests it checks the identifier and every chunk.
For older attachments without manifests, only archive integrity and declared
size, when present, are checked. Import leaves live conversations unchanged
and sends no receipts. Deletions elsewhere after export leave the archive intact.

## Signing in with a test identity

Choose Sign in on the start screen, enter the password and choose Sign in
with this identity. In discovery mode the browser verifies the address
signature with the selected node's key before sending HELLO. In manual mode
you choose the address. In both modes HELLO exposes the permanent device ID
before signature verification, including to a TLS proxy operator. Avoid
untrusted addresses for sign-in.

For browser-created identities the master key in the worker signs a one-hour
delegation to a separate Ed25519 device key. The original seed object is then
released. The device signs a proof bound to both ephemeral session keys.
The browser verifies the node's reciprocal proof. Supported Ed25519 nodes
bind their ID directly to the transport key and use the same ID in the proof.
Sign-in stops if session proofs are unsupported. Disconnect terminates the
worker. Delegation validity uses the local clock, so clock skew can block
sign-in.

### ID lookup

After sign-in paste the invitation or full contact ID and choose Check contact
key. The selected node alone receives the query and sees the lookup key.
A missing record here says nothing about other nodes. The browser matches
the ID and checks the document with the shared veil-identity module.
Supported signatures are Ed25519 and Ed25519 hybrids with Falcon-512 or
Falcon-1024. Both components are mandatory for hybrids.

The browser then verifies the device list signature and requests each
device's ML-KEM certificate. Each certificate must match a listed device,
pass signature and validity checks and contain a valid ML-KEM-768 public
key and usable X25519 exchange key. The whole lookup has eight seconds.
If a certificate starts within four seconds, the browser can fetch the
documents once more within the deadline and repeat signature and time
checks. An incomplete set leaves no partial result. Success displays the
ID of the device that signed the document. Reachability for messaging
remains untested. Results last only for the session.

For contacts with multiple devices the browser encrypts separately for each
verified device, each with its own key chain. In each active conversation
the client refreshes the contact document every 10 seconds for multiple
devices and every minute for one device. Before sending a direct message
to a multi-device contact it performs an extra fetch. For channel messages,
comments and posts it fetches all multi-device recipients' documents in
parallel. It waits for fresh confirmation from each before signing and
sending. Earlier background replies cannot satisfy this check. A changed
document or an eight-second timeout stops the exchange in this conversation
and cancels automatic retries for this contact.

Check the contact key again to get the current device list. Unacknowledged
text remains in history for manual retry. A single-device contact or a
background operation can still use the old list until the next check.
On receiving an owner-signed revocation the browser remembers the revoked
device locally. A subsequent lookup returning an old document with that
device active blocks the exchange. Only tags computed with the profile key
persist for this check. Before initial receipt of revocation, after clearing
site data or after storage rollback, the node can still conceal revocation
using an older valid document.

After rechecking, the client loads only active device chains. Device order
does not affect chat history. Older builds tied history to the first device.
On first opening legacy history the browser searches the document including
revoked keys and saves an encrypted reference. If that key is already absent,
migration cannot locate the old history automatically.

### Test conversation

After signing in choose Copy invitation and share the link over a trusted
channel. It contains the public identity key. Paste an invitation from the
installed xVeil app or a full ID into the contact invitation or ID field.
The browser computes the ID locally and displays it in that field. It ignores
the invitation address and keeps the selected node.

Publish keys on both sides. The sender checks the recipient's ID and selects
Request chat. If the conversation is closed, the recipient sees the claimed
sender ID. Select Verify sender to fetch keys and check the packet. Treat
the ID as potentially forged until verified. Accept the request separately.
The sender can repeat a timed-out request.

One connection supports up to 63 verified conversations. Opening another
stops delivery to the oldest until reopened. Its saved history stays local.

After an address change or brief disconnect the browser also resumes receiving
in background chats with accepted contacts. It verifies keys on the new
connection first, prioritizing background chats with incoming messages
waiting. A temporarily missing record gets two more attempts. Manually
opening a chat takes priority. The recovery list stays in memory until
sign-out or reload. A fresh sign-in avoids fetching the whole address book.

A message in another chat sets a New activity marker. The marker survives
reload and clears when the conversation opens. The contact record has the
same length in either state. Authentication of the encrypted ID covers
the marker state. The message and marker commit together before acknowledgment.
A new connection rechecks the selected contact and recipients of text awaiting
confirmation in the current session. Reopen other chats from the list as
needed. Background delivery is unreliable when the browser suspends or
closes the tab.

Unverified senders' incoming packets stay in memory for up to 30 seconds,
limited by remaining delivery lifetime. Up to 32 packets can wait, including
at most 16 per claimed sender. Disconnect clears the queue. There is no
deferred delivery.

When reconnecting within the session the client fetches the selected
contact's keys from the connected node and opens the chat after verification.
Drafts stay in tab memory until switching contacts, signing out or reloading.
If an invitation or reply is lost, the browser retries the same request up
to three times at intervals of 3, 15 and 45 seconds within two minutes.
The recipient need only accept once. Acceptance, a reciprocal invitation
or sign-out stops retries.

One check mark indicates sending without acknowledgment. Two mean the
contact's app confirmed delivery. Direct text gets up to three retries with
5, 15 and 45 second delays pending confirmation. After a disconnect, retry
remains possible for two minutes from sending even after switching chats.
Background verification leaves read status unchanged. Session memory holds
the last 128 pending message IDs and recipients. Text comes from each chat's
encrypted history. Sign-out, reload or eviction from history stops retries.
After automatic retries run out without confirmation, click the retry icon
by the timestamp. Each verified chat supports requests, acceptance, short
messages, reactions and attachments. Keep both clients open.

Click the smiley by a message to choose a reaction or enter your own emoji.
Selecting the same reaction again removes it. Each participant has one
reaction per message. Available glyphs depend on the bundled Noto Emoji
font. Both contacts must be online to exchange reactions.

Click the paperclip in the message field to send a file from 1 byte to
16 MiB. Attachments never open automatically. Check their source before
opening them.

For files up to and including 128 KiB the client sends data immediately.
It accepts up to two incomplete files per chat for two minutes. Without
acknowledgment the browser queries transfer status up to three times within
the current session. The recipient can acknowledge storage again or request
missing pieces. After a disconnect check file status and resend manually
if needed. Encrypted chat history allows 480,000 Base64 characters for
these attachments. Shared documents and community history can use unused
space. A new invitation preserves saved attachments.

For larger files the client sends a descriptor and checksums. Two check
marks acknowledge the descriptor. The recipient selects Download while the
sender is online. The browser requests up to 16 missing fragments at a time,
checks each SHA-256 and stores the file encrypted. One download per chat
can run. Restart downloads after a disconnect. Only complete single-message
descriptors with up to 64 hashes work. Each chat reserves 32 MiB for such
files. Save important files separately.

The exchange uses xveil/inbox, WireEnvelope, Forward and veil-e2e. Packets
stay out of offline mail.

After signing in expand Saved conversations. Select an ID to fetch keys
again and open history with that identity. The browser shows up to 100
contacts and also supports manual ID lookup. Reading history requires
successful key verification through the selected node.

IndexedDB holds encrypted contact IDs, the last 100 messages per chat,
up to 512 incoming IDs for deduplication and veil-e2e encryption state.
Record counts and sizes are locally visible. A new message and key state
commit together before sending the packet or acknowledgment. Conflicting
writes across tabs or damaged history end the session. Whole-database
rollback remains possible.

Delivered means the contact acknowledged the message ID. One device's
response suffices. Without acknowledgment delivery is unknown. A retry
preserves the original ID and timestamp. If only the acknowledgment was
lost, the receiving browser replies to the known ID again without adding
a row. Each chat remembers up to 512 incoming IDs for this purpose.
A transport receipt alone cannot set the second check mark.

The local Chrome test checks requests, acceptance and two-way exchange
with a Rust fixture acting as the peer and validating packets. A second
scenario uses two isolated Chrome profiles publishing keys and locating
each other through a shared DHT handler. The fixture forwards encrypted
packets between WSS sessions on a predefined route. Tests cover incoming
requests, acknowledgments, messages both ways, reloading both clients and
resuming the conversation. The test then corrupts a record and checks that
history fails to open.

Chrome interoperability with the native client was tested on macOS and
a Blackview BV6600Pro running Android 11 through an isolated Veil node.
The phone used ADB port forwarding. These tests did not separately verify
public network routing.

### Shared documents

In an accepted chat expand Shared documents and choose Create shared
document. Select a note, task list or calendar. Check the contact ID and
choose View only or Allow editing. The browser creates an empty document
and invites only that contact. Add content after delivery confirmation.
If confirmation is lost, Retry resends the original invitation.

An independent browser identity can create documents. A linked browser
opens received documents and permits edits with owner authorization.
The owner's private key copy lives in this chat's encrypted history.
Clearing site data can destroy access to it.

Select the access row above a document to allow editing, grant read-only
access or revoke access. Revocation can replace an unacknowledged send
in the queue. It takes effect on receipt. Each permission change generates
a new key and preserves the current text or entries. After revocation the
owner retains a readable copy. To restore access choose Invite again and
select permissions. The browser generates a new key and invitation. Copies
already saved by a contact cannot be erased remotely.

In Tasks an editor can add tasks, set deadlines, edit descriptions and mark
completion. In Calendar create events, choose start and end times, specify
a location or mark All day. Times use the device time zone. Click the pencil
to edit an entry. Delete in the editor requires confirmation.

Editing requires two participants and an editor role granted by the owner.
You can resend an edit awaiting confirmation. If the version changes during
entry, reopen the document and compare changes.

Verified revocation closes the editor and date and time pickers, hides the
document and drops its unsent edit from the queue. Read-only access keeps
the document visible and closes the editor. Reopen after access is restored.
An offline browser cannot learn of revocation until it reconnects.

#### Notes

A note appears after verification of the owner's invitation. If you have edit
permission and are the only other participant, choose Add line. The browser
encrypts the text, signs the change and sends it to the owner. A linked
browser can also add lines. It verifies linking before sending and signs
with its device key. If the note changes during input, copy your draft and
reopen the note.

Devices of one identity share edit numbering. A verified snapshot with
another device's competing edit in the same position leaves the local
version intact and displays a warning. Adding lines and resending pause.
Copy the text and compare it with the owner. These conflicts require
manual resolution.

The browser also verifies edits from other devices of this identity.
The signing key must remain active in the identity's verified device list.
A document sent by the note owner cannot supersede that list. A lost
acknowledgment triggers up to three retries within the session at intervals
of 5, 15 and 45 seconds. The browser checks permissions and retransmits
the saved edit with the same ID, creating no extra event or version.
After reload, retry manually. Delivery confirmation cannot guarantee the
owner applied the change. The browser acknowledges invitations and edits
after saving them in encrypted history. A receipt implies no consent to
collaborative editing.

An edit arriving before the invitation is saved with its text hidden.
Once invited, the browser checks continuity of access since the grant
and shows the latest version. Revocation followed by a new grant requires
a new invitation.

The WasmGC module validates the signed access log, current epoch key
and encrypted changes. Text predating the invitation is available through
an owner-signed copy under the new key. Chat history stores encrypted data.
Reopening rechecks permissions and signatures. Verified revocation blocks
older invitations.

The browser accepts full note snapshots. Concurrent owner and editor
changes merge within one access epoch. The owner can send just new encrypted
text operations when the browser already has the required history and key.
The browser verifies the entire merged log before acknowledgment. Resending
an unacknowledged local edit keeps its original ID even after other changes.

To verify an owner's or editor's signature the native client needs their
signed identity document. The browser includes the owner's public document
with the first encrypted invitation. The recipient checks that the sender
is the owner and that the device key can sign the root entry. The editor's
edit signature provides verification without requiring a shared channel.
An enclosed document replaces a known one only if neither revokes the device
and the enclosed document confirms the device key at the current time.
This lets the next edit carry a renewed delegation without overriding a
known revocation.

Each document allows 32 control records and 32 content operations, plus one
final snapshot on revocation. Each chat holds up to eight documents with
48,000 bytes reserved. Including signatures and key envelopes, documents
can use up to 384,000 bytes by borrowing unused attachment space. One
incoming snapshot is limited to 96,000 bytes. Preview uses plain text.
Granting rights requires a full snapshot.

Revocation needs only a verified chain of owner records extending the known
access history. The browser checks such revocations even with missing content
or an oversized snapshot. This check supports up to 128 control records
and 256 chunks of 1,800 bytes per transfer. An access chain alone cannot
open a document or acknowledge its contents.

### Communities and channel replies

An accepted chat with an owner shows Contact's communities when the
owner's app sends signed community information. The browser checks the
recipient, community identifier and snapshot SHA-256, then verifies the
original description signature with the owner's valid key. It shows the
founding name and description, ID and current names of accessible channels
from the verified log. Renaming a regular channel keeps history. Archiving
hides the channel and attachments. Restoring it triggers a fresh check of
permissions and the history boundary.

Channels use a WebAssembly module built from `tool/space_policy.dart`
which calls the same `foldControlLog` as native xVeil. The browser needs
WasmGC. The log holds up to 144 entries. The owner signs membership and
permission changes. Members can sign checkpoints for their own posts.
Gaps, invalid signatures or unsupported authors prevent application of
the new log. Archived channels stay hidden.

Private text channels have a lock icon. Reading requires the current
channel key from the community owner or an authorized administrator.
The browser checks sender authority and signature, recipient, membership
and visible history boundary. An invitation document cannot replace a
verified administrator document already held by the browser.

A signed key change hides the channel until a new grant arrives. The old
key alone cannot open even earlier messages. Creating a private channel
and rotating its key leave ordinary channels readable. Select Request
under a message to download a file. The sender's device checks current
channel access even for earlier messages. Request unfinished downloads
again after rotation.

Only members with current access receive private channel replies. The browser
checks connectivity to them before sending. Reactions and withdrawals use
the current channel key even on old messages. For a clock lagging the epoch
start or key grant by at most five seconds, the browser timestamps the reply
or reaction at the start of access. This correction applies only to that
outgoing record. Greater skew blocks sending until access starts. Such
reactions cannot be published community-wide.

Encrypted history per chat holds up to 16 cards totaling 384,000 bytes.
Communities have 48,000 bytes reserved. The rest depends on unused
attachment capacity. Reopening the chat checks signatures again.

Ordinary text channels display up to 32 member messages and your replies
from the start of the log in one current epoch. The browser checks recipient
membership, key envelope inclusion proof, sender signature, posting rights
and each author's message chain. Join-time history starts strictly after
joining. Date-based history includes the specified date. A chain gap
rejects the entire incoming set. Encrypted local history stores records,
public copies, the signed change log, author documents and the key envelope.
Rereading requires valid keys and an envelope at most seven days old.
The channel list accounts for viewer permissions. A role downgrade alone
no longer hides the whole channel. Verified member removal hides their
channels and preserves the signed log to prevent older snapshots restoring
access.

Save embedded attachments directly. For external attachments choose Request.
If the channel owner is online and retains the file, the browser requests
chunks, verifies hashes and offers to save files up to 16 MiB. Attachments
remain outside direct chat. Losing access cancels unfinished downloads.
An owner-signed removal decision hides both message and attachment.
The encrypted log record remains for later signature verification.
Moderation decisions are available in the native app. After removal or
blocking, remaining members can read the next epoch when the owner signs
a key change and issues new envelopes. This still requires an uninterrupted
chain from the start of the author's log.

For known authors, keys verified when opening the contact take priority.
For others the browser matches the key to the author ID or verifies the
signed identity document forwarded by the owner. In that case the browser
does not separately fetch fresh author device revocations.

Once history arrives the browser accepts individual member messages
forwarded by the owner. Members can also send their own signed messages
directly when both contacts are open in the session and the owner's history
is loaded. Messages appear in the original channel. The member receives
acknowledgment after a joint transaction for both chats. If a description
is represented by its identifier and hash, the browser checks them against
the saved description. Missing entries, conflicting versions and invalid
signatures block acknowledgment. Supported updates are acknowledged after
encrypted history storage. Redelivery leaves one copy.

To reply, open verified chats with every member during this session and
return to the owner. The card lists chats needing verification. Select
the icon beside a missing ID to verify the member's key. Then return to
the community owner. No contact requests are sent automatically. Expand
Contact's communities, select the community and channel. Matching names
show a distinguishing ID fragment. Choose Reply in the open channel.
The send dialog also displays its name.

A membership, group key or policy version change cancels the action and
closes the editor to keep a draft from reaching new members. Recipients
are checked again before signing messages, posts and comments. A temporary
disconnect from one member leaves the editor open so you can copy the text.

A linked browser can reply if it has received the channel key. Replies
require posting rights in that text channel and a community of 2–64
members. The reply limit is 240 characters. Attach a PNG, JPEG or WebP
photo up to 16 MiB. The browser generates a JPEG thumbnail up to 12 KiB
counted against shared community history capacity.

The browser picks the next sequence number across the identity's available
community history. Each device has its own signed message chain per channel,
so two devices may simultaneously send replies with the same number. The
browser checks another device of its own identity against the document
obtained during link verification.

The browser encrypts a reply under the current community or private channel
key and signs with the device key. Each recipient gets an individually
encrypted packet containing the author's replies and device document.
Private channel messages travel separately per key version and stay out
of general distribution. The recipient uses the owner's verified permission
log. The browser commits all send chain states together with the message
before transmission. Another tab's conflicting write cancels the entire
write and send. A disconnect during transmission can prevent some recipients
receiving the reply. A local copy alone cannot confirm delivery.

One chat can assemble up to 32 community snapshots concurrently with 510
fragments total. Documents have the same separate allowance. When space
runs out the browser evicts the transfer that has waited longest for a new
fragment. Duplicate fragments cannot extend the 90-second assembly deadline.

The browser acknowledges a complete channel snapshot after verifying and
saving all entries. Unsupported data or invalid key grant proofs prevent
acknowledgment. Redelivering a stored snapshot recovers a lost acknowledgment
without duplicates.

Choose Reaction on a shared channel message or post. Pick an emoji or type
one in Other emoji and press Enter. A new reaction replaces the last one.
To withdraw it reopen the menu and choose Remove reaction. A check mark
indicates your selection. Reactions default to members only.

For a public post enable Public reaction before choosing an emoji to sign
an extra public copy. Your emoji and ID can then be seen outside the
community. Replacing a public reaction is also public. To return to private
reactions first withdraw the public one and reopen the menu. Previously
received copies may remain with others. Sending requires permission to
write and available chats with all recipients.

The browser stores reaction replacements and withdrawals to prevent old
message copies restoring a reaction on sign-in. If the clock moves backwards
it also keeps each author's highest numbered record. Public reactions keep
the full chain of signed changes and corresponding encrypted entries.
Each community permits up to 128 reaction records within the common history
limit. Editing post text preserves reactions.

In an open chat expand Contact's communities → Feed. It displays the
owner's and members' posts across the owner's communities, newest first.
Member posts show the first 12 author ID characters beside the community
name, extending the prefix when necessary to distinguish authors. The feed
appears when at least one post is visible. The browser verifies the signed
permission history as of publication and checks current access. Edits replace
text. Deletion hides the entry and attachments. The browser keeps the signed
chain including deletions to verify redelivery. First receipt time comes
from this device.

A community holds up to 32 entries across authors including edits and
deletions within the overall card limit. The browser checks each author's
chain independently from its first entry. Post versions 5–8 with signed
checkpoints are supported. Private posts require the current epoch key.

To publish text open the community in the owner's chat and choose Write
post. Check the audience in the editor before sending. Text is public in
a public community and encrypted for current epoch members elsewhere.
An independent browser identity can publish with permission in communities
of up to 64 members if chats with every other member are available and
history has room for the post and checkpoint.

From your text post's ⋮ menu choose Edit or Delete. Confirm deletion.
After delivery it hides the post from the feed without erasing earlier
copies. Even after losing posting rights you can delete while you retain
read access. Changes to stale versions fail. Reopen the post.

Choose Comment to respond beneath a post. By default only members see the
text, even under a public post. Discussion stays beneath the post, separate
from channel messages. To address a specific member choose Reply from the
comment's ⋮ menu. The same menu lets you edit or delete your own comment.
Replies remain linked when the original comment changes.

Under public posts enable Public comment to send a signed public copy
alongside the encrypted message. Readers outside the community can then
see text and author ID. Every new reply defaults to private. Replies to
private comments cannot be public. Editing preserves visibility. Deleting
cannot retract copies already received.

Open a community in Contact's communities and choose Manage channels.
With management permission you can create a regular text channel, change
its name and description, make it the default or restore it from archive.
Assign another default before archiving the current one. New channel history
starts at joining.

Choose Create category to group channels. Select a category when creating
or editing a channel. No category returns the channel to the community
root. Categories can collapse, be renamed or be archived when they contain
no active channels. Restore an archived category before restoring its channel.

Channel changes require an independent browser identity, space in the log
and the ability to send changes to every member. Use native xVeil to
configure private channels or send to groups larger than 64 members.

### Chat media

Choose Chat media in an open conversation to view photos, music and videos
from available history, newest first. Download larger attachments in the
conversation first. Opening the list does not start playback. Select a file
to open it locally and seek with browser controls. In Music the next track
starts when the previous track ends.

The browser needs support for the format and codec. If playback is unavailable,
save the file from the message. Switching chats or signing out closes the
player and revokes the temporary file URL. The media library creates no
additional disk copy.

### WebRTC calls

Both devices must open the accepted contact's chat. In the browser choose
Call or Video and confirm. In the Android, macOS or iOS app tap the phone
icon and select an audio or video call. The app chooses the route. If the
web client missed the check, open the chat in the active tab and try again.
Calls to a browser require WebRTC
in the system WebView. Enable P2P for the contact and, when receiving calls
in the app, allow direct calls for this identity. Anonymous routing disables
this mode.

Choose Audio only to answer video calls without a camera. Microphone and
camera access are requested after confirmation. To share a screen, select
a window in the browser's system dialog. The other person sees the chosen
window instead of the camera, without system audio. Sharing ends by
restoring the camera's previous state.

Signaling uses the encrypted Veil conversation without entering history.
It can include network addresses and reaches the contact's authorized
devices. WebRTC carries audio and video directly. No external STUN or TURN
servers are configured. Direct connection across networks behind NAT can
fail. Calls support two participants. Keep the conversation open. Closing
the chat, leaving the browser client, locking the app or minimizing it on
a phone ends the call. Use standard mode for ordinary app-to-app calls.

### Publishing on the selected node

Choose Publish public keys after sign-in. Sign-in alone leaves the DHT
unchanged. For browser-created identities the client sends a signed identity
document, device list and ML-KEM and X25519 key certificate. A linked
browser sends only its own certificate.

Mailbox keys rotate by epoch. The profile stores a checkpoint initialized
with the first epoch. Only observed monotonic time advances it. The epoch
never decreases and an invalid tag rejects the record without falling back
to calendar time, as on native devices without a publication time source.
Elapsed time accrues only while the page runs, so rotation can lag wall
time. The outgoing key remains available for decryption during overlap to
preserve in-flight mail. Publication currently lacks protection against
record rollback. Other nodes can retain these details after the session.
Closing a tab cannot erase them. Use a test identity only.

After every STORE the browser sends FIND_VALUE over the same connection.
It waits up to eight seconds for a matching request ID and compares the
published records byte for byte. Success confirms only that node's reply.
Availability elsewhere and long-term retention remain unverified.

Once enabled, publication repeats on key changes and reconnects, including
through another verified node on your list. With multiple IDs the current
node appears under connection status. Copy its full ID if needed. Enable
publication again on your next sign-in.

This separate test format loses the key when site data is cleared. Pages
on one origin share storage even under different paths. Real identities
would require an isolated origin and a review of the update mechanism.
The `protocol/src/hybrid.rs` module supports FN-DSA-512 and FN-DSA-1024.
Signatures use PADDED encoding for native verification compatibility.

## Build

See [building, testing and publishing the Web preview](BUILDING-EN.md).

## Direct WSS access

The [GitHub Pages preview](https://veilnetwork.github.io/xVeil/app/) is
for test identities only. The build pins three trusted IDs. The client
finds current production WSS addresses via Nostr and verifies announcement
signatures. It contains no built-in IP list. Browser network diagnostics
show the selected node's address.

Within a profile the browser remembers the latest verified linking
document's issue time and rejects earlier documents. Clearing site data
removes this marker. It cannot distinguish documents with equal timestamps.

For a seed with a permanent public IPv4 address, use the local listener and
publication settings below. Instead of a tunnel, forward HTTPS on port 443
only from /ws to http://127.0.0.1:8080/ws. Enable HTTP/1.1 and WebSocket
Upgrade and Connection headers in nginx. Issue a short-lived IP certificate.
With IP-capable Certbot and an HTTP webroot on port 80, use this example.

```sh
certbot certonly --webroot -w /var/www/veil-acme --preferred-profile shortlived --ip-address "$IP"
```

Run `certbot renew --deploy-hook "systemctl reload nginx"` twice daily.
Monitor certificate expiry and HTTP-01 path availability.

After building the protocol and running npm ci, run the following check as
a separate service every 20 seconds from the browser directory. NODE_ID must
contain the full seed identifier from the local configuration.

```sh
VEIL_WSS_IP="$IP" VEIL_WSS_NODE_ID="$NODE_ID" \
VEIL_WSS_ENDPOINT_FILE=/run/veil-wss/endpoint node src/direct-seed.js
```

Only this service should be able to write to its dedicated /run/veil-wss
directory. Give Veil read access and the same VEIL_WSS_ENDPOINT_FILE path.
After two successful WSS identity checks the service atomically updates
the file. Failure removes it. If the service stops, Veil ignores files
older than 60 seconds. Earlier announcements remain on relays until expiry.

## Test seed

The pinned Veil 0.12.14 submodule supports VEIL_WSS_ENDPOINT_FILE.
On a dedicated test seed, enable global.bootstrap and include Nostr in
global.meeting_points. Preserve other transports. Add a dedicated listener
and configure rendezvous.

```toml
[[listen]]
transport = "ws://127.0.0.1:8080/ws"

[rendezvous]
name = "testnet"
key = ""
legacy = false
```

Reserve port 8080 for this listener. The tunnel exposes the entire port.
Keep administrative interfaces and IPC elsewhere. Install cloudflared and
Node.js and run `npm ci --omit=dev` in browser. For connectivity checks copy
`web/protocol/veil.js` and `web/protocol/veil_bg.wasm` from the same build
to matching relative paths on the seed.

Replace `<node_id>` below with the node's 64 lowercase hexadecimal ID digits.
The tunnel service needs no private key. Create a private directory with
mode 0700 for the address file. Run Veil and the tunnel as the same
dedicated user with the same environment setting. For example, use
Environment=VEIL_WSS_ENDPOINT_FILE=/run/veil-web/endpoint in both systemd
services. Adjust paths in this example for the tunnel service.

```ini
[Service]
User=veil
RuntimeDirectory=veil-web
RuntimeDirectoryMode=0700
Environment=VEIL_WSS_ENDPOINT_FILE=/run/veil-web/endpoint
Environment=VEIL_WSS_NODE_ID=<node_id>
WorkingDirectory=/opt/xveil/browser
ExecStart=/usr/bin/node src/tunnel.js
Restart=always
RestartSec=15
```

The service starts cloudflared tunnel --no-autoupdate --url http://127.0.0.1:8080.
With `VEIL_WSS_NODE_ID` configured it checks the node ID and waits for an
encrypted keepalive acknowledgment. Failure prevents address publication.
Without the variable it requires a valid Veil HELLO response with a different
identifier. Opening a WebSocket or echoing the original packet is insufficient.
This mode checks reachability only. Set the ID to authenticate the seed.
Update both protocol files together with `src/tunnel.js`.

Before publishing, the service tests external WSS twice using fresh
connections. Two consecutive successes trigger an atomic address write.
It then checks connectivity and refreshes the file every 20 seconds.
Failure immediately removes the file and resets the two-success requirement.
A new address gets up to 16 failed attempts before its first success to
allow DNS propagation. An address that has already worked gets 10 consecutive
failures. systemd then restarts the service. Veil ignores files older than
60 seconds, checks for changes every 10 seconds and republishes every two
minutes. Monitor nostr.browser events and relay acceptance counts. After
shutdown the old announcement can remain visible for five minutes.

The browser looks up Nostr events of kind 30078 with a d tag derived from
keyed_label and the .wss.v1 suffix. For a test tunnel the content is
`wss://<name>.trycloudflare.com/ws`. The rendezvous key affects only the
label. Relays see that label and the client's IP address. For one node the
browser first queries relay.damus.io, nos.lol and relay.primal.net. If no
announcement matches or discovered addresses fail it also tries nostr.mom,
nostr.oxtr.dev, offchain.pub and relay.snort.social. Reconnection or discovery
for multiple nodes queries all seven concurrently to compare address versions.
Manual WSS entry disables these queries unless fallback is enabled. With
an ID the browser requests up to 64 announcements per relay and selects
nodes locally. The relay query omits the ID list.

For multiple IDs the browser checks each node's address signature and
connects sequentially. The initial exchange allows eight seconds per node.
Sign-in requires the tag `["veil", publicKeyHex, signatureHex]`. The node
signs the UTF-8 string `veil.wss.v1\n<d>\n<created_at>\n<url>` with Ed25519.
Time is decimal integer Unix seconds. BLAKE3 of the public key must match
the independently obtained ID. The Nostr signature is verified separately.
Announcements without node signatures are for connectivity tests only.
Announcements link changing addresses to a seed's permanent public key.

If no relay completes a response and no matching address is available, the
browser reports discovery unavailable. In custom mode it separately reports
when at least one relay completed but no fresh match exists. On the public
network both cases suggest that nodes are unavailable. Sign-in retries
automatically. Check connection performs one test.

After disconnection and on sign-in the browser requests fresh announcements
and compares them with saved ones. When relays fail or return older records,
the client may use an earlier advertised address.

When signing in with a local key, the browser stores up to 16 encrypted
signed announcements in IndexedDB. Enter the same network name, rendezvous
key and trusted ID. The network key, trusted ID list and manual addresses
stay outside this record. On read the client rechecks network label, ID,
both signatures and expiry. It checks the node itself before exchanging
data. Addresses leave discovery five minutes after publication. The next
cache access removes expired records. A one-off signed-out test leaves
profile storage untouched.

For each network label and Veil key pair, the client chooses the newest
signed record even if the Nostr publisher changes. The smaller ID breaks
timestamp ties. When a node ID is supplied, addresses signed by that node
take priority. A one-off check of a single node tries its cached address
first where available. An unresponsive address is skipped until the next
attempt. Freshness depends on browser and seed clocks.

Enter WSS manually when relays are unavailable. Reserve public Quick Tunnels
for test setups. TLS terminates at Cloudflare.

## Native interoperability checks

Run the following command in browser to test a conversation with two devices
belonging to one contact.

```sh
CARGO_TARGET_DIR="$(mktemp -d)" cargo test --manifest-path protocol/Cargo.toml --locked
```

The test covers addressing, replies after restart, duplicate suppression,
expired keys, removing a device and reading a legacy record.

Chrome transport fixtures create temporary profiles without mining PoW to
avoid exhausting node connection timeouts during profile creation. They
test unlocking and data exchange. PoW tests live in `test/pow.test.js`.

Build browser_hello from the pinned Veil revision using a separate
CARGO_TARGET_DIR. From browser after building the Web client, run the following.

```sh
native_target="$(mktemp -d)"
(cd ../third_party/veil && CARGO_TARGET_DIR="$native_target" cargo build --locked -p veil-node-runtime --example browser_hello)
sh test/native.sh "$native_target/debug/examples/browser_hello"
```

The script starts and stops the example on 127.0.0.1:18088. A local TLS
proxy uses a temporary certificate. Tests cover a wrong ID, altered
signature and damaged encrypted reply, followed by three successful
connections by address, discovery and cache.

For persistent connections the fixture sends a reciprocal request, checks
the browser's next request, closes the socket and repeats after automatic
reconnection. This takes about 45 seconds. It then tests local-key sign-in,
wrong-password failure before connecting, replay rejection on both sides
and sign-in failure without session proof support at the node.

The fixture verifies the document signature with the native library.
In one session it omits certificate storage and checks rejection of the
whole set. In another it passes the record and read request to the normal
Veil handler. Lookup tests cover malformed input, missing records, damaged
signatures, expired documents, substituted IDs, unsupported signature types
and successful verification of native Veil documents. Separate checks cover
device list and certificate signature tampering and valid key retrieval.
Nostr relays are simulated. The signed test/fixture.json record came from
the veil-nostr browser_fixture example.

### Routing through a standard node

From browser reuse native_target. Free loopback TCP ports 18088 and 18089
and UDP ports 39999 and 39998. Set TMPDIR=/private/tmp/ on macOS.

```sh
(cd ../third_party/veil && CARGO_TARGET_DIR="$native_target" cargo build --locked -p veil-cli --no-default-features --features allow-empty-seeds)
sh test/cli.sh "$native_target/debug/veil-cli"
```

The test creates two temporary nodes with distinct keys and normal PoW
difficulty, disables discovery and starts both veil-cli processes on
loopback. Two Chrome profiles publish keys, exchange messages and resume
the conversation after reload.

For one profile the fixture repeatedly interrupts connectivity and simulates
Nostr relays. Initially all relays fail, then return empty responses.
On the next attempt only a fallback relay knows the address. After the
first disconnect it supplies a new address while the primary relay returns
the old one. After the second disconnect both relays know only the old
address. The fixture checks that the browser switched to the new address,
retained it across the second disconnect and restored the selected chat.

A signed address for the second node then appears. The fixture stops
forwarding first-node replies while keeping the WebSocket open. The browser
must detect timeout, switch to the second node and return to the first
after losing the second connection. At every transition the test checks
the active ID, requires publication confirmation and verifies history and
two-way delivery. The second profile connects directly to the same node.

Two failure scenarios use one ID. During recovery a manually configured
tunnel once echoes the initial packet without a Veil response. On first
sign-in via automatic discovery a stale tunnel does the same while a
fallback relay supplies a new signed address for the same node. The new
tunnel closes the socket without replying on the first attempt. The browser
retries it while retaining the verified address. Both scenarios require
successful ID-verified connection.

For manual connection the fixture leaves four consecutive addresses silent.
After 32 seconds the browser must report a connection problem and keep
the session. The fixture then interrupts text transmission after the
sender logs it. The browser switches to a second manual address with the
same trusted ID. Once it restores sending while another chat is open.
The second time, after reload, the test retries manually and checks the
original ID on both sides.

The node selects a route by HELLO device ID. The receiver also verifies
the intended instance. After attachment exchange the test reopens encrypted
history in Chrome and checks PNG display, WebM video, WAV seeking, advancing
to the next track and closing the player when leaving chat.

Call tests cover rejection, leaving a chat while waiting for an answer,
two-way audio reception, video decoding, muting, camera replacement and
stopping all tracks. Chrome uses virtual camera and microphone inputs and
test canvas frames for screen sharing. Test the system source picker,
audible speech and LTE separately. The script stops the process and removes
temporary node data.

### Exchange with native xVeil

On manual CI dispatch, Browser protocol and packaged WebAssembly checks
three Chrome profiles followed by native interoperability through a local
node. Libraries and CLI come from this revision's submodules. The native
test gives the browser a node address via a simulated fallback relay with
a rendezvous key and simulates file transfer losses. On push and pull
requests `node test/chrome.js` separately checks discovery and rotation
using local Veil test responses. These tests avoid public relays.

Install the main app dependencies and set XVEIL_HV_DYLIB to the absolute
path of this revision's hidden-volume library. On macOS, after building
veil-cli and the browser client, run the following in browser.

```sh
export TMPDIR=/private/tmp/
(cd ../third_party/veil && CARGO_TARGET_DIR="$native_target" cargo build --locked -p veilclient-ffi --no-default-features --features allow-empty-seeds,node-embedded)
export VEIL_FFI_DYLIB="$native_target/debug/libveilclient_ffi.dylib"
XVEIL_WEB_PAIR=1 sh test/cli.sh "$native_target/debug/veil-cli"
```

A temporary Chrome profile sends an invitation to a test identity created
by native RealVeilStack in a separate container. MessagingService accepts
and replies. Before inviting, Chrome performs consecutive lookups and checks
that only the last contact's result reaches the UI.

The fixture also calls from Chrome and back from the native test.
Both sides confirm call freshness with a one-time code and take turns
declining. Control packets must stay out of history. The fixture then
loads the native calling page in a second Chromium context and passes
signaling through MessagingService. WebRTC counters confirm audio samples
and decoded video frames on both sides. The test checks hangup without
requesting physical camera or microphone access.

Checks cover text, byte equality of 128 KiB and 280,017-byte files and
acknowledgments both ways. With `XVEIL_TEST_FILE_LOSS=1` the fixture also
drops a fragment of the first file and the first acknowledgment, then
checks recovery. Two interrupted document and community transfers must
leave the next update free to proceed before they expire. During linked
editor connection the fixture loses the invitation response and checks
the browser retries the same recipient and content. It separately drops
the first text acknowledgment. The browser reuses the message ID and the
native client acknowledges again. The recipient must retain one row.

The fixture checks reassembly of encrypted Veil packet fragments and xVeil
file chunks. Routing uses device IDs while conversation encryption retains
identity binding. The browser receives packets at both identity and device
inbox addresses.

For a note the native sender encrypts text before granting access, gives
the browser edit permission and signs a copy under the new key. The native
client sends a damaged invitation and an update, then checks the send queue.
Only the update receives acknowledgment. Chrome reopens the chat and checks
that text stays hidden. Upon receiving a valid invitation it shows the
latest edit.

Chrome adds a line before the first channel data exchange. The native
service rejects a substituted editor document, then accepts the genuine
change. The test checks storage, signatures, edit chain and decrypted text.
The owner sends one concurrent edit without history or keys. Chrome checks
for both edits before and after reopening. The owner then revokes access.
After signed revocation a marker with the hash of the owner's last decision
replaces the invitation.

For a channel the test first sends two records with one damaged signature
and checks neither displays. After signature correction Chrome opens the
messages and sends two replies with a chat reopen between them. The fixture
checks the native sender queue. The browser acknowledges the complete
corrected snapshot while the damaged one stays queued. Multipart replies
request one acknowledgment after assembly. Native GroupService verifies
and decrypts replies, then adds a message and sends updated history without
retransmitting the key. Chrome rechecks the saved envelope for the same
epoch and displays five unique messages. The owner sends short and long
messages without a full snapshot. The fixture checks both entries in Chrome
and the sender queue. Only correctly signed messages leave the retry queue.

The browser creates two posts, edits the first and deletes the second.
The fixture compares signed chains and feeds on both clients. Run the pair
test with `XVEIL_TEST_PUBLIC_POSTS=1` for public posts. By default posts
are encrypted. In public mode the fixture compares signed public copies
with originals and checks that private replies remain excluded. It also
checks public reaction replacement and removal after reopening, switching
to private reactions and withholding acknowledgment of forged data.

In this mode a browser administrator creates a category and channel, moves
the channel into the category, renames, archives and restores it. The native
client checks signed changes and the browser reopens the stored channel.
The fixture verifies replies, edits and deletions both ways, rejection of
stale edits and discussion content after reopening.

In another community a second native member signs their messages. In public
post mode they also issue a private channel key as administrator. The fixture
sends a damaged invitation followed by a valid one. It verifies acknowledgment
only of the second, a private reply and persistence after reopening.
Substituting the owner's document for the member's must fail. The fixture
checks both chains, a separate member update and reading after reopening.
Sending stays disabled until the second contact is verified. Then both
native clients must decrypt three browser replies, two in «дизайн» and
one in «general». Replying to an unknown channel fails. The UI test
`flutter test --platform chrome test/communities_test.dart` checks identically
named channels with different permissions on a narrow screen.

The second member then sends damaged and genuine messages directly.
The test checks only the genuine one is acknowledged and stored in the
owner's channel. A separate IndexedDB check simulates a conflicting write
in one of two conversations and verifies rollback of the whole transaction.

The native client then signs a delegation for a new browser key. The fixture
creates a signed device group and a v1 response with its ID, manifest hash
and source device address. The browser rejects an incompatible version and
a damaged document. After reload it opens the saved key, receives and accepts
an invitation from a third profile and receives a message. The native client
sends signed device group history. The browser reopens it after tab reload
and messages the third profile. The native client rejects the first copy
before storage. After browser reload the fixture compares the signed copy
with the first attempt and checks contact and delivery status. Source device
acknowledgment must empty the queue.

After signing in again the browser downloads a device history file. The
fixture compares its name and all 12,719 bytes with the original. In reverse
the browser sends an attachment to the third profile. The native client
receives the signed reference, requests the file from the browser and checks
all 13,401 bytes. The fixture also checks the sender removes a snapshot of
two signed records from its queue after browser acknowledgment.

The fixture opens a native note in the browser, creates and edits another,
checks rejection of stale draft saves and compares new version bytes on
the native device. In a separate shared note a second native client grants
the linked identity edit permission and verifies browser signature and edit
text. The source device signs another edit with the same sequence number.
The fixture checks that the conflict warning and browser text survive
sign-in and that revocation hides the note and prevents sending.

The browser then completes an owner's task, rejects an event with an invalid
interval and creates a valid event. The native client verifies changes and
event deletion. Revocation hides both the task list and calendar.
Cloud tests cover file and folder renaming, moving and deletion, saving a
trash copy and restoring after reload. With `XVEIL_TEST_FILE_LOSS=1` the
fixture simulates failure to send the first link verification request and
waits for automatic sign-in retry. It also interrupts downloading before
deletion and verifies after sign-in that the cloud original remains and
no delete command is queued.

Finally the native client revokes delegation. The fixture waits for session
termination at the next browser document check, then verifies that the sender
has stopped using the previous recipient list. After reload the browser must
reject the revoked key even without a reachable node. A damaged revocation
marker is separately tested as a storage error. This test runs without
the native UI.

## Quick Tunnel test

For a test with a real node run this command from `browser`.

```sh
XVEIL_TEST_TUNNEL=1 sh test/cli.sh "$XVEIL_E2E_VEIL_CLI"
```

Supply the absolute path to veil-cli. You need the built Web client,
Chrome, cloudflared and free ports TCP 8080, TCP 18088 and UDP 39999.
The fixture creates a temporary node without Nostr publication. Logs show
`opened` as WebSocket opening time in milliseconds and `sent` and `received`
as Chrome message counts. The `Test socket closed` line reports how many
messages the bridge passed to the node and received back. The tunnel permits
one connection per attempt using a one-time WebSocket header value.
Chrome verifies the node ID and waits for encrypted keepalive confirmation.
If QUIC fails retry with `TUNNEL_TRANSPORT_PROTOCOL=http2`.

For a local HTTP proxy set `XVEIL_TEST_CHROME_PROXY`, for example to
`http://127.0.0.1:10808`. This applies only to test Chrome. The local page
loads directly. On successful WebSocket opening the log reports the status
and Cloudflare data center code if present in CF-Ray. Only header categories
are logged for Origin and Access-Control-Allow-Origin.

When [opening a WebSocket](https://datatracker.ietf.org/doc/html/rfc6455#section-4.1)
the browser sends the page origin, for example `https://veilnetwork.github.io`,
in `Origin`, excluding the app path. WSS does not require the response header
`Access-Control-Allow-Origin: *`. For servers restricting origins check that
the page origin is allowed. HTTP 101 confirms socket opening. Success requires
Chrome to connect twice with different one-time codes and receive a Veil
confirmation on each connection.

To check from another network, enable `test_quick_tunnel` on manual GitHub
CI dispatch. After saving the browser archive the test starts a temporary
public tunnel on Linux over HTTP/2 and IPv4. Ordinary CI runs do not create
a public tunnel.

The command `node test/tunnel-live.js` opens a temporary public address only
for a test echo server on 127.0.0.1:8080. It needs cloudflared on PATH and
a free port. It checks address assignment, external WSS, Chrome HELLO exchange
and file removal on shutdown. It neither publishes to Nostr nor uses a user
profile. For ENOTFOUND first check DNS for the assigned name. The cloudflared
ready status confirms a Cloudflare connection but cannot guarantee name
availability.

On external WSS failure the test reports local DNS A and AAAA results
and requests A from one trycloudflare.com zone server for diagnostics.
A failed check removes the address file even after earlier success.

For WebSocket HTTP 530 failures `src/tunnel.js` looks for a
[Cloudflare code](https://developers.cloudflare.com/support/troubleshooting/http-status-codes/cloudflare-5xx-errors/error-530/)
in the first 16 KiB within one second. Only status and the detected code
are logged. For example, [1033](https://developers.cloudflare.com/support/troubleshooting/http-status-codes/cloudflare-1xxx-errors/error-1033/)
means Cloudflare could not locate a reachable cloudflared instance.
Chrome hides this response body from JavaScript.

### Comparing two WSS routes

To distinguish connectivity issues from Veil message processing, test one
temporary tunnel over two routes. This requires Chrome, the `browser`
dependencies, SSH access to your VPS and cloudflared on that VPS. Free
local ports 8080 and 19053. On the server free port 38080 and restrict SSH
forwarding to loopback.

In the first terminal replace `my-vps` with your own server address and run
the following command.

```sh
ssh -T -o ExitOnForwardFailure=yes \
  -R 127.0.0.1:38080:127.0.0.1:8080 -D 127.0.0.1:19053 my-vps \
  'timeout 180s cloudflared tunnel --no-autoupdate --url http://127.0.0.1:38080'
```

Once cloudflared registers the connection, open a second terminal in
`browser`. Replace `example` with the assigned name.

```sh
XVEIL_TEST_CONTROL_PROXY=socks5://127.0.0.1:19053 \
XVEIL_TEST_WSS_URL=wss://example.trycloudflare.com/ws \
node test/wss-compare.js
```

Two Chrome instances concurrently test the ordinary route (`direct`) and
proxy route (`control`). Each round sends 64 KiB of random data in 1, 2
or 4 KiB blocks and checks every reply. The local server accepts only
one-time test connections. Results show WebSocket opening in `opened`,
bytes reaching the server in `atOrigin` and bytes returned to Chrome in
`received`. Exit code 0 means all six transfers finished within 30 seconds
each. Close SSH and the temporary tunnel after testing.

Different results indicate route dependence. The proxy may also change
the Cloudflare edge, so this test alone cannot identify the cause or
assign responsibility.
