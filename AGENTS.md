# Working rules

- Commit project edits at the end of each work cycle. Do not sign or push commits unless the user asks.
- After a stand test, close the app instances you started and verify their processes have exited.
- Launch macOS stand apps and run Flutter tests with `TMPDIR=/private/tmp/`. The host's default temporary directory may be on `/Volumes/cfb`: rebuilt ad-hoc apps repeatedly request removable-volume access there, and folder-sync security tests correctly reject fixtures beneath its group-writable parent.
- Before Rust builds using `/Volumes/cfb/target`, verify `/Volumes/cfb` is mounted on a different filesystem from `/`. Stop the build if that mount disappears; an existing directory alone does not prove the external disk is mounted.
- Use separate external `CARGO_TARGET_DIR` directories for different checkouts and dependency-overridden probes. Verify the selected library's provenance before testing or installing; a clean source tree alone does not validate a cached binary.
- Release dependency changes before releasing xVeil. If `third_party/hidden-volume` or `third_party/veil` contains changes not included in a published dependency release, first publish the corresponding hidden-volume and/or Veil releases, verify their tags and release artifacts, and pin xVeil to those released revisions. Only then build and publish the xVeil release.
- On the Windows 11 test stand, never place test builds, downloads, extraction directories, build caches or test temporary files on the system drive C:. Before testing, select Y: or Z:, verify its free space, and redirect the test's TEMP/TMP and workspace paths there. If no suitable drive exists, stop the stand test rather than falling back to C:. Do not remove existing system-drive files without the user's approval.
