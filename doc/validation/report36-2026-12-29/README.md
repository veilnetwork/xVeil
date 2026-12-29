# Report 36 verification, 2026-12-29

## Dependencies

- H1 and H2 reproduced against hidden-volume 2.8.0. Version 2.8.1 locks
  serde_json 1.0.157 and pin-project-lite 0.2.19. The dependency findings
  did not establish a remote JSON input path in the storage library.
- H3 concerned the optional UniFFI generator. The default FFI build no
  longer pulls in the generator. With all features enabled, Cargo metadata
  resolves basic-toml to tools/askama-toml with no registry source. The
  adapter re-exports toml 1.2.3's from_str for Askama. Cargo audit still
  reports RUSTSEC-2026-0374 by package name. Cargo deny passes without the
  old exception. Both checks are prerequisites for release signing.
- H4 referred to test doubles behind cfg(test). No Veil production change
  was warranted.
- H5 identified areas to review. Extracted the version audit, I/O and
  conflict resolution methods from the folder sync engine. Kept the public
  entry points and the export plan used by the settings screen.

## Behavior verified

- A file kept only for trash recovery must remain restorable. The local API
  must reject new downloads and further ranges without a live reference.
  An incomplete reference scan, session change or profile change makes old
  grants unusable. Unrelated deletions allow a fresh reference check.
- Browser session cleanup runs once. Stale callbacks cannot resume a
  closed session. File tests cover the inline limit, the first byte over
  that limit and the 16 MiB offer limit.
- Sync tests exercise overlapping changes, malformed retained manifests,
  duplicate remote paths and clock discontinuities.

## Local checks

- hidden-volume pre-tag gate with all features, 824 passed and 5 ignored.
  Generated Kotlin, Swift, Python and Ruby bindings without tracked changes.
- Veil 0.12.15 library tests for ogate, veil-dispatcher, veil-e2e,
  veil-identity and veil-node-runtime, 2,034 passed and 11 ignored.
  Three admin socket tests timed out under a shared temporary directory.
  The entire runtime suite passed using a private temporary directory and
  four test threads.
- Flutter analysis clean. Post-refactor selection of folder sync, attachment,
  API identity and cloud tests on macOS, 350 passed and one Linux-only skip.
- Browser WASM build and all 172 Node tests passed.

This was a review of the reported paths and targeted regression testing.
It did not cover every line of the November changes.
