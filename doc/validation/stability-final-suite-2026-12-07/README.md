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
