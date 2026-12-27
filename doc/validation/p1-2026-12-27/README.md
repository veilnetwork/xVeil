# xVeil P1 verification, 2026-12-27

Starting revision `40d04ef83` after the P0 release. Veil `d95a37e5`
and hidden-volume `580232b` are unchanged. GitHub returned no open
issues for veilnetwork/xVeil. The review also covers prior user reports,
the changes since 0.14.13, packaging from clean checkouts and failures
in the current regression run. Higher impact means lost connectivity,
unexpected network use or a blocked installation.

## Desktop updates

| Impact | Reproduction before the fix | Fix and regression |
| --- | --- | --- |
| High, unexpected network access | Enable automatic downloads and DHT, fail preference writes, turn both off. The controller still reported automatic downloads enabled. | `5fd767550` applies restrictions for the session even when the file is unwritable. Enabling new permissions requires a successful save. The old persisted value can return after restart. |
| High, session isolation | Start a check, lock the profile and return a late successful download. The launcher received zero cancellations. | `5fd767550` cancels the HTTP request and DHT lookup, notifies the launcher and ignores stale completions. |
| High, future installations blocked | Leave the activation directory behind as after a process interruption. Every later activation failed with “file exists”. | `4d7179850` uses OS ownership of a file handle. Tests check interrupted activation, simultaneous writers and retry after close. |

The two new Flutter lifecycle cases failed before the fix. Both passed
afterwards alongside the existing two desktop settings and button cases.
The button test waits a minute, checks no automatic restart occurs, tries
a busy restart and then a permitted click. It uses a test controller.

From `native/desktop-update`, `go vet ./...` and `go test -race ./...`
passed on macOS ARM64. All seven Go tests passed on Linux ARM64 in an
isolated container and on Windows 11 x64. The Windows test executables
were built from the same source, verified by SHA-256, run with all test
paths on Y: and removed after process exit. The launcher also compiled
for x64 and ARM64 on each desktop OS. The trial uses a child process
fixture. It does not install a live release or test the full Flutter UI.

## Native setup and delivery

The macOS run used new private Cargo target directories for the CLI and
Veil FFI from the same checkout, the hidden-volume library and the
filesystem fixture. Checked pinned revisions, source paths in Cargo
dependency files, SHA-256, the Veil ABI and storage contract including
50 method checksums before testing. Flutter used `TMPDIR=/private/tmp/`.

The two serial stages in `scripts/run_flutter_suite.sh` passed separately.
The multi-source history overlap case passed in 95 seconds. The expired
edit case passed in 78 seconds, including background queue cleanup,
raw storage verification and fresh delivery after restarting the clients.

## iOS build and cold launch

All four issues below blocked the first clean build on the affected
configuration. Tested in a separate checkout with local clones of the
two pinned dependencies and fresh external targets. No release binary
or production profile was used.

| Before | Correction and observed result |
| --- | --- |
| The storage packager compiled all three libraries externally and then failed in lipo looking for two paths under the checkout's target directory. The clean dependency also lacked the generated Swift reference headers. | Package the actual external archives for the Flutter plugin. Compared device ARM64 and both extracted simulator slices byte-for-byte to the outputs of the pinned hidden-volume build. A mock packaging failure preserves the previous framework. |
| WebRTC failed linking host protoc against macOS 27.3 TAPI targets. Setting use_lld=false still selected lld for that host tool. | Select the compatible macOS 26.5 SDK for host tools through the GN wrapper. Host protoc and libwebrtc built successfully. No change to the iOS SDK or pinned Veil checkout. |
| Flutter reported an architecture error even though its framework contained both architectures. The installed lipo rejected the two-architecture verification. Veil and the tunnel support ARM64 Simulator. | Runner requests ARM64 explicitly for simulator builds. Excluding x86_64 alone had still left both architectures in the Flutter script environment. The built Runner reports arm64. |
| SDK 27.3 rejected iOS deployment targets below 15. Five CocoaPods targets inherited the old project minimum even after changing explicitly configured targets. | Apply a floor of 15 to the app, tunnel and pods for SDK 27 only, including inherited pod settings. Podfile.lock changed only by the Podfile checksum. Xcode reported BUILD SUCCEEDED. |

Five regression cases in `scripts/test_ios_storage.py` passed. A new
iPhone 17 Simulator on iOS 26.5 first displayed the storage access warning
for its group-writable data directory. After restricting only that
disposable simulator's data directory to its owner, the cold launch reached
the Russian unlock screen. Both Runner processes exited and the disposable
simulator was removed. No permission override was accepted. This smoke
test covers startup, not unlock or physical-device interaction.
