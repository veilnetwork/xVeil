# Multi-device verification, 2026-09-30

[Русский](MULTIDEVICE-VERIFICATION-2026-09-30.md)

> Historical report. The [current suite](../test/e2e/multi_device_e2e_test.dart)
> requires five minutes offline for cases 4/9. Case 10 now checks absence for
> three minutes and recovery after A returns. A separate harness covers
> [multiple processes](../test/e2e/multi_device_process_e2e_test.dart).
> These test changes do not revise the September 30 results.

## Test environment and scope

Three or four app instances shared one Dart process on one Mac. A and B
had separate device keys for identity X. C and D had keys for identity Y.
Each instance opened its own encrypted container, started a real embedded
Veil node and initialized the app providers. The network used three real
local relays. The tests ran from `test/e2e/multi_device_e2e_test.dart`.
All nodes and relay processes stopped after each case.

This exercise covered the network protocol and persistence. It did not
measure macOS notifications, microphone quality, camera use, real NAT or
battery life. One or more days offline, system clock changes, interruption
during a write and five to ten physical devices require a separate rig or
controllable clocks. Untested items on the original checklist do not count
as passes.

## Results

| Case | Connectivity and action | Expected | Observed |
| --- | --- | --- | --- |
| 2, 8 | A/B/C online, C → X | A and B get one incoming message each, state converges | PASS. One message on each with the same ID. Group logs and history converged. |
| 3 | A/B/C online, A → C | C receives the message and B sees one outgoing copy | PASS. C received it, B saw the outgoing copy with the same ID and A/B converged. |
| 5 | A↔C before B joins, then B links | B automatically receives earlier history | PASS. A sent two historical entries and the contact. B got the outgoing message with the original ID once. |
| 1, 6 | C → A/B, then A → C while B is online | Both ring, answering one stops the other, B does not intercept A's outgoing call | PASS after fix. Both rang with the same callId. A answered, connected to C and stopped ringing on B. After hang-up A reached C while B was online without B intercepting. Both calls carried media packets in both directions. |
| 4, 9 | B offline while A↔C exchange messages, then C offline and A/B online | B catches up in both directions without duplicates | PASS. B got the incoming and outgoing messages with correct directions and IDs. A/B logs and histories converged after reconnection. The offline interval was about a minute, not an hour. |
| 4, 10 | A → C while B offline, then A/C offline and B online | Architecture offers no recovery guarantee without an available source | EXPECTED LIMIT. C received the message and A saved its mirror in the group log. Both shut down. B still lacked the entry 180 s after starting. Copies for sibling devices deliberately bypass relay mailboxes. The strict probe remained red and was excluded from nightly CI at the time. |
| 7 | A → C, 150 KiB file while B online | B receives the record and bytes | PASS after fix. B downloaded automatically from A. All 153,600 bytes matched and the record appeared once. Before the fix the mirror had `size=null`, so automatic download never started even after 300 s. Manual requests worked. |
| 7, B offline | B offline during file send A → C, then C offline and A/B online | B receives the record and bytes after reconnecting | PASS. B got an outgoing record with the same ID and automatically downloaded 153,600 bytes from A with C offline. |
| 20 | A edits while B applies `deleteMessageLocally` to the same ID during a partition. Actions run in sequence while the other device is disconnected | `msgGone` removes the row on both after reconnection | PASS after fix. A/B logs and visible histories converged and both removed the row. Previously A kept its edit because log recovery skipped deletions and edits. Delete-for-everyone conflicts and a truly simultaneous race remain untested. |
| 44 | A+B and C+D online, A → C | All four receive one logical message and both pairs converge | PASS. A/B/C/D each received the same ID once. Logs and histories converged in both pairs. |

B answering (case 37) after the fix worked without a prior direct B↔C
session. The offer contained C's physical device return address. B sent its
answer and subsequent signals there. C accepted the answer for the active
callId, stopped A ringing and connected to B. Both received encrypted media
packets and C received B's hang-up. This passed with the ordinary native
library without establishing a B↔C connection in advance.

For passing text cases, the checks covered direction, identical IDs, absence
of duplicates and convergence of the entire signed device log and message
history after background synchronization finished. Cases 4/9 covered B
reconnecting while A remained available. Case 10 records the accepted design
trade-off when both A and C are unavailable.

## Test environment limitations found

The first run revealed three sources of false failures. The fixture did not
load the FFI library before opening the container, inserted the direct
device-key address into an identity-key invitation, and failed to restart B's
node under the adopted identity after linking. These were fixed in
`test/e2e/device_fixture.dart`. The fixture also began starting the history and
settings synchronization bridge used by the app screen. The subscription
must live as long as the device. Reading the provider once left its handlers
unretained.

With three instances sharing a process, the last instance's document source
for signature verification overwrote the first two. Each source now registers
for its instance's lifetime. A separate test checks coexistence and shutdown.
The shared process registry can still supply an instance with a document its
network has yet to receive. These runs therefore cannot prove identity
document propagation across processes. This matters particularly for C+D in
case 44 and for revocation.

The first 4/9 run falsely reported a duplicate log entry. The old oracle
keyed the chain by `(identity, seq)`, although A and B sign with separate
keys and may use the same sequence number. The new comparison uses
`(identity, device signing key, seq)`. Negative checks remain covered.

Sending a small file through a content manifest saved the outgoing row
without `fileSize`. B mirrored the row and its auto-download policy rejected
the unknown size. The sender now saves `bytes.length`. An end-to-end test
confirmed automatic receipt and byte verification.

## Outstanding checks

These runs do not establish a pass for checklist items 11–19, 21–36, 38–43
and 45–63. They require separate tests for load, key removal and revocation,
network partitions, groups and settings, TTL, replay, crash consistency and
scaling. Some have unit tests. Those tests cannot establish the result of a
three-device end-to-end run.
