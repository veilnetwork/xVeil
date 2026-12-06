# Current stability regression — 2026-12-07

The full main Flutter suite was run against xVeil `ce5fe89e1`, Veil
`85486446` and hidden-volume `580232b`. The subsequent
`0032c05b7` changed only Python packaging tests and validation
documentation, not application or native runtime sources.

## Verification

- Rebuilt the hidden-volume and Veil native test libraries from the pinned
  local checkouts in their separate checkout-specific targets, with
  `--locked --offline`. Veil test features were
  `node-embedded,packet-tunnel,allow-empty-seeds,test-low-difficulty`;
  release stripping and LTO were disabled for the test dylib. The
  filesystem fixture was also rebuilt and explicitly required.
- Checked the exported native Veil ABI and the storage UniFFI contract,
  all required exports, and all 50 method checksums against current
  bindings before running the suite.
- `flutter analyze --no-pub`: no issues found.
- `flutter test --no-pub --concurrency=6 --reporter json`:
  **13,732 passed, 222 skipped, zero failed**, with a successful terminal
  reporter event and process exit code zero. 1,130 test suites, 13m31s.
  The stderr log was empty. The count excludes test-runner hidden loading
  events. Skipped cases retain their individual opt-in/platform gates.
- The actual mixed native local-network scenario and the transport
  interruption/credit regression run with the exact matched signed macOS
  libraries passed separately (191 tests); see
  [native progress validation](../native-stream-write-progress-2026-12-07/README.md).
- No stand application or Flutter test runner remained after completion.

Evidence in `/private/tmp/xveil-stability-final-suite.7tBLsSfL/`:
`results.jsonl`, `test.stderr`, `analyze.log`, the three native
build logs, native SHA-256 inventory and source revision files.

## Scope still requiring physical confirmation

This is strong source/native regression evidence, not proof that all
hardware, networks, and operating-system integrations are defect-free.
The final matched-ABI Windows 10/11 app and physical call/quick-unlock
scenarios have not been rerun with the new transport ABI. Prior Windows
and Android qualification remains useful but does not replace current
Windows qualification. The authenticated Windows connection is awaiting
the independently confirmed SSH host fingerprint; host verification was
not bypassed. No release or production deployment was performed.

## Current physical Android follow-up

On BlackView BV6600Pro, pulled only the installed synthetic QA package
and verified its APK byte-for-byte against the qualified
`xveil-native-progress-qa.apk` (the current Veil ABI).
The existing test identity unlocked by pattern from a completely stopped
process; the real native stack became ready, the identity was unchanged,
and the accepted contact survived.

In the actual quick-unlock settings, the existing durable pattern was
confirmed enabled. Enabling biometric enrollment, entering the synthetic
identity's password and saving reached the Android system
`BiometricPrompt`. Cancelling it produced the explicit cancellation
message, rather than a false save success. After another complete process
stop and restart, the original pattern still opened the same identity
with the same contact and a ready native stack. Successful fingerprint
authentication still requires the user's physical finger; this does not
claim that the device's fingerprint keystore was exercised successfully.

The contact invitation sheet was also checked at the device's actual
1.7 density, with the 3-button system navigation area beginning at
physical y=1362. The share tab's bottom action ended at y=776.2 logical
(about 42 physical pixels above the system bar); the add-contact action
ended at y=777.2 logical (about 41 pixels above it). With the system
keyboard visible (top y=879), the add action moved to y=493.1 logical
(about 41 pixels above the keyboard). This addresses the overlap shown
in the user's Android screenshots.

Evidence: `/private/tmp/xveil-final-android-qa.CkWNEF/final-abi-quick-unlock-result.json`.
The QA process was stopped, debug forwarding removed, and no primary
xVeil data or OS settings were modified.

## Windows 11 reconnect and matched ABI qualification

The independently trusted SSH host entry was restored and password
authentication succeeded without relaxing host-key verification.
On the Windows 11 Y: stand, applied the source delta to the prior
verified checkout and compared the SHA-256 of every transferred file.
Rebuilt native Veil `85486446` and the matching Flutter profile AOT.
The actual bundled DLL passed the exported ABI-contract check.

- DLL SHA-256: `3D49192575A83491AF55A1F48CCA5EF4171860DA84050BD9DDFD293C970141A6`
- AOT SHA-256: `5BC5DDEC28FE61D6AFBBD0D12BBE5494DB2F5D579B178BB722EF557F89074E23`
- 48 tests passed on the actual Windows 11 host (mixed native
  three-node scenario, stream credit and diagnostic journal), exit zero.
  This includes real messages/files, cold reopen, and port teardown.

Interactive AOT launch created the expected Y: process but the unlocked
window/native runtime could not be confirmed without the desktop user's
response. The process was stopped and its temporary scheduled task
removed; both were confirmed absent. No system disk build or production
change was made. Windows 10 qualification of this exact ABI remains
pending.

Evidence: `/private/tmp/xveil-final-windows.PbV32N/final-rebuild-native.ps1.log`,
`final-hook3-build.ps1.log`, `final-abi-win11-tests.log` (same directory).

## Poco follow-up

The user confirmed installation of the separate QA package. Created a
new synthetic encrypted identity, using the testnet build, and observed
the real native stack ready. Enabled post-restart biometric unlock
without a pattern, entered the synthetic password and pressed Save.
The actual system biometric prompt displayed its fingerprint request.
No successful physical scan was observed before the stand was closed.
The synthetic external recovery file and debug forwarding were removed;
the QA app remains installed for a later attended test, stopped. The
primary xVeil installation was not touched.

Win10's updated release-mode stand bundle was rebuilt on Y: with its
VM-only PathProvider entrypoint, copied locally, and independently
verified against both expected hashes. The bundled DLL uses the already
qualified Veil `85486446` hash; the Win10 AOT SHA-256 is
`C7BD0C54430A3DC43FF93C7F1E76F4B042769EABC93A44949229E7E947CD4BD5`.
The VM SSH account/address receipt is missing; the current VM address
was requested rather than guessing a host. No transfer to the VM
or new physical Win10 result has yet occurred.

On Poco's existing synthetic profile, the password unlock was successful
and the biometric-only enrollment advanced from the application
authentication prompt to the separate OS key-store authentication
prompt. The second prompt was not completed during this run. The test
process and debug forwarding were again stopped; the primary app
remains unchanged.

### Successful attended Poco fingerprint test

With the user present, successfully completed biometric-only enrollment
on the current matched-ABI QA package. The settings screen returned to
Privacy and, on reopening quick-unlock settings, both biometric and
post-restart entry remained enabled with the pattern disabled and no
unconfirmed-storage warning. Then force-stopped the process, verified it
was gone, and started the app again. The system fingerprint prompt
appeared automatically without tapping the biometric button. The user
authenticated; no identity password was entered after restart. The
same synthetic identity opened and the actual native stack became ready.
The test process was stopped and the debug forward removed.

Evidence: `/private/tmp/xveil-final-android-qa.CkWNEF/poco-final-biometric-result.json`.
The primary app and its data were unchanged.

### Final Windows 10 cold startup

With the user's restored VM connection, confirmed Windows 10 build
19045 and a running interactive desktop. Transferred only the prepared
40.99 MB release-mode test archive; no compiler or build cache was
installed in the VM. Verified the SHA-256 of the extracted AOT and
native DLL against the Windows 11 producer's record before launching.
The physical VM opened an application window and loaded
`veilclient_ffi.dll` and `hidden_volume_ffi.dll` from the exact matched
bundle. The stand reported no startup exception and its process exited.
The temporary scheduled task was removed and no owned process remained.

Evidence: `/private/tmp/xveil-final-windows.PbV32N/win10-final-abi-smoke-result.json`.
This verifies current Windows 10 application startup and native loading;
cross-device signaling/media remains a separate live-network check.

### Current Windows 11 ↔ Poco end-to-end checks

Started the exact matched Windows 11 profile AOT and the current
Poco QA APK, opened the synthetic identities (Poco by fingerprint),
and observed both real native stacks ready. Initially the testnet
configuration did not discover a peer; both packaged and compiled-in
seed lists were empty. Registered the actual Poco LAN endpoint in the
Windows test node using the synthetic identity's invite. No production
seed, firewall, or host configuration was modified.

| Scenario | Observation |
| --- | --- |
| Contact invite Windows → Poco | Incoming in 11.53 s |
| Accept contact | Both sides can message after 0.58 s |
| Text Windows → Poco | Received in 0.56 s |
| Text Poco → Windows | Received in 0.57 s |
| 1 MiB Windows → Poco | Completed in 3.69 s, exact SHA-256 |
| 1 MiB Poco → Windows | Completed in 4.85 s, exact SHA-256 |
| Audio call Windows → Poco | Ringing, active P2P, audio transmit bytes and receive samples advanced on both endpoints, remote hangup |
| Audio call Poco → Windows | Ringing, active P2P, audio transmit bytes and receive samples advanced on both endpoints, remote hangup |

No audio content was recorded; this confirms real audio transport,
not subjective audibility or video quality. This is a direct LAN
testnet-peer qualification, not proof that a separately deployed
testnet seed is reachable. Both stand processes exited, the temporary
Windows task and both debug forwards were removed.

Evidence: `/private/tmp/xveil-final-windows.PbV32N/`
`final-cross-text-results.json`, `final-cross-file-results.json`,
`final-cross-call-win-poco.json` and `final-cross-call-poco-win.json`.
