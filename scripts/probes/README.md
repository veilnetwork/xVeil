# Trusted-device system-vault qualification

These stand probes compile the production adapter
`lib/data/storage/trusted_renewal_vault.dart` with the secure-storage plugin
version pinned in the xVeil lockfile. They use a synthetic wrapping key under
a fresh random handle. They do not open an xVeil profile or use a recovery
secret.

- macOS: `scripts/probes/probe_trusted_device_vault_macos.sh`. Builds a sandboxed,
  host-architecture application under a unique temporary bundle directory.
- Android: `scripts/probes/probe_trusted_device_vault_android.sh <adb-serial>`.
  Installs an isolated package (refuses to replace an existing package),
  verifies that each process has exited, and uninstalls the probe afterward.
- Windows 11: `scripts/probes/probe_trusted_device_vault_windows.ps1`. Requires a
  fresh `Y:\xveil-vault-probe-<hex>` or `Z:\xveil-vault-probe-<hex>`
  workspace containing the script as `run.ps1`, the production adapter as
  `trusted_renewal_vault.dart` and the common entry point as `probe.dart`.
  Invoke with `-Root`, `-SdkSeed` and `-PubSeed`; the SDK and cache seeds
  are read-only inputs. If Visual Studio has multiple instances, select the
  one with the ATL toolset via `-VisualStudioInstance`. All copies, build
  artifacts and explicit temporary paths are on the chosen test drive. The test-only path-provider adapter
  redirects application support there; the real DPAPI vault implementation
  is unchanged.

All probes write/read the fixture, start a new process and read it again,
delete it, then start a fourth process and confirm absence. Reports are
written under `/private/tmp/` on the Mac or the isolated workspace on
Windows. The probes are not release builds of xVeil.

The separate native integration test
`test/native/trusted_device_renewal_live_test.dart` verifies encrypted profile
persistence, the real Veil renewal and unchanged identity/device binding;
its system-vault boundary is a fixture. Running both kinds of qualification
covers those boundaries without touching a user's actual recovery material.
