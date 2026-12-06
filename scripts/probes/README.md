# Trusted-device system-vault qualification

These stand probes compile the production adapter
`lib/data/storage/trusted_renewal_vault.dart` with the secure-storage plugin
version pinned in the xVeil lockfile. They use a synthetic wrapping key under
a fresh random handle. They do not open an xVeil profile or use a recovery
secret.

- macOS: `scripts/probe_trusted_device_vault_macos.sh`. Builds a sandboxed,
  host-architecture application under a unique temporary bundle directory.
- Android: `scripts/probe_trusted_device_vault_android.sh <adb-serial>`.
  Installs an isolated package (refuses to replace an existing package),
  verifies that each process has exited, and uninstalls the probe afterward.

Both probes write/read the fixture, start a new process and read it again,
delete it, then start a fourth process and confirm absence. Reports are
written under `/private/tmp/`. The probes are not release builds of xVeil.

The separate native integration test
`test/native/trusted_device_renewal_live_test.dart` verifies encrypted profile
persistence, the real Veil renewal and unchanged identity/device binding;
its system-vault boundary is a fixture. Running both kinds of qualification
covers those boundaries without touching a user's actual recovery material.
