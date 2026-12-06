# Windows local QUIC and hosted-node failure diagnosis — 2026-12-06

## Reproduction

The Windows 11 stand uses a dedicated worktree and temporary paths on Y:,
with locked sources and Flutter 3.44.0. The first Windows mixed-native
attempt correctly refused the broad ACL on the test drive. The test now
exercises exact, scoped ACL approval for its own synthetic fixture (for
both profile ancestry and the runtime root), without altering host ACLs.
It also flushes the diagnostic sink after moving it away from the fixture
before deleting the fixture, to avoid masking a primary error with a
Windows file-sharing error. Peer polling uses 500 ms rather than 20 ms
because the native IPC query limiter permits 10 queries/second and a
short Windows handshake must not exhaust the budget. The convergence
deadline remains unchanged.

Once the real runtime was admitted, all three nodes started and bound
their local UDP ports, but each observed zero peers for 60 seconds.
Native logs showed explicit joins and repeated 10-second connection
timeouts. Two independent ordinary UDP loopback transfers in the same
Flutter test runner succeeded (loopback-bound and wildcard-bound
receivers). The native ordinary QUIC regression reproduced the timeout
on an unpatched Windows build. The existing promoted/punched socket
roundtrip already passed.

## Fix

Veil `5d336fe8` does not apply the external-interface pin to a resolved
loopback destination, including IPv4-mapped loopback. This is local
traffic only; the existing external-interface policy remains in force
for all non-loopback Windows destinations. Resolved address candidates
with different routing policies do not reuse the same configured socket.
The promoted socket also keeps local routing for a loopback peer.
No firewall rules, system adapter settings, or production network
configuration were changed.

In xVeil, a hosted identity's node-start failure used to be silently
discarded. The session now keeps its own per-identity error and records
an error-journal entry; activation publishes the corresponding offline
node status and typed runtime failure, not a stale or fake connected
status from another identity. Another identity's successful activation
clears that failure, and session teardown retires the errors. Any
partially started messaging service stays owned for teardown.

## Verification

- Windows: the native ordinary QUIC test failed before the fix with
  `ConnectTimeout(10s)`; the seven focused QUIC tests passed after it.
- Windows: fresh MSVC Veil FFI built from the patched checkout,
  SHA-256 `8DE038C6A2ACEE038EA10D79CA9C3E505F84888A920A12C5491398B590B27C0B`.
  Full actual three-node mixed-identity scenario (network convergence,
  text, two exact 1 MiB attachments, cold reopen, and port teardown)
  passed in 15 seconds. Another 119 relevant Dart tests passed.
- macOS: seven focused QUIC tests, 167 relevant Dart regressions, and
  actual mixed-native test passed. The qualification dylib was rebuilt
  with `CARGO_PROFILE_RELEASE_STRIP=none` after the local linker emitted
  an unloadable LINKEDIT string pool; its hash and load were checked.
- Windows AOT baseline built successfully on the physical Windows 11
  machine with pinned Flutter and the previously verified current media
  engine. The updated stand-only entrypoint keeps PathProvider directories
  on Y:. Its window opened, its isolated support profile existed, and
  its process exited. The initial five-second smoke did not verify
  rendered content or native module loading; native runtime coverage
  comes from the mixed test above.

Evidence: `/private/tmp/xveil-final-windows.PbV32N/` on macOS and
`Y:\xveil-final-stability-d6dab91e689a` on Windows. No app, binary or
identity from this test was deployed to production.

## Additional physical-device qualification

- Windows 10 (build 19045): the same patched native test executable ran
  all seven focused QUIC tests successfully. A separate AOT bundle
  displayed the welcome screen, loaded both native core DLLs and exited.
  This is startup and transport coverage, not a claim of full
  Windows 10 cross-device UI coverage.
- Android 11, BlackView BV6600Pro: installed a separately named,
  signed ARM64 profile APK with verified current Veil and hidden-volume
  binaries, on testnet. The regular application and its data were not
  modified. Created an encrypted synthetic identity, saved its recovery
  certificate through Android's real document picker, completed PoW,
  and unlocked after a cold restart first by password and then by a
  configured 3×3 pattern. Starting biometric-only configuration reached
  the real Android biometric prompt. Cancellation reported cancellation,
  rather than success or unavailable key storage; cold restart and the
  previously saved pattern still opened the same real identity.
  Successful fingerprint authentication itself remains unverified.
- Physical Windows 11: both scoped ACL warning pages were exercised
  with session-only consent, without changing the filesystem ACLs.
  For the synthetic recovery certificate, a stand-only file-picker
  implementation chose a fresh path under Y: and the real save flow wrote
  the certificate. Created a separate unencrypted synthetic identity and
  completed PoW. The production file-picker and startup code were not
  changed for this fixture.
- Windows 11 ↔ BlackView, both current profile AOT builds on testnet:
  added the Android fixture's known LAN transport to its synthetic
  invite, submitted and accepted a real contact request, observed
  messaging enabled on both ends, and delivered new text in both
  directions. Sent and downloaded independently generated 1 MiB files
  via the real attachment path in both directions. The receiver outputs
  compared byte-for-byte equal to their corresponding sources on the
  test host; elapsed send-to-download times were 5.20 s and 5.46 s.
  This is a local cross-platform functional test, not a performance
  benchmark, internet relay qualification, or a call/media test.

The additional physical records are in
`/private/tmp/xveil-final-windows.PbV32N/` and
`/private/tmp/xveil-final-android-qa.CkWNEF/`. No biometric secret,
password, invite or recovery certificate is included in this report.

A subsequent forced stop of the Android fixture established that its
process had exited. Windows accepted a new outbound message while the
phone process was absent. After Android relaunched and the real pattern
unlocked the same identity, its accepted contact was still present and
the queued message arrived within 1.12 seconds of the ready-state check,
without another manual peer join. Both test app processes were then
closed and verified absent; the two owned loopback forwards and Windows
scheduled launch/capture tasks were removed.
