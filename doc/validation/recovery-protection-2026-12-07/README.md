# Recovery certificate protection modes

The existing random-code XVRC v1 remains the default and is still
accepted. Two explicit XVRC v2 modes preserve the exact sovereign
public/private material and node ID:

- User password: Argon2id with random salt, 128 MiB, four passes, the
  existing parallelism. The UI requires at least 12 characters, exact
  confirmation, and warns about offline password guessing. The new
  format fixes the KDF costs before processing unauthenticated input.
- File only: a deliberately unprotected bearer credential. The user
  must affirm the warning before generating it, and explicitly choose
  to use it when restoring. No external key is needed. The format
  remains authenticated and node-ID-bound, but possession of the file
  is sufficient for authority. It is not advertised as secret encryption.

The protection mode is bound to the native authenticated envelope.
Relabeling or tampering with it cannot turn a password-protected or
legacy certificate into a file-only credential. Export and reissue
preserve the identity. Old offline copies cannot be revoked, and
reissue warns accordingly.

Onboarding can change the protection of the already-minted identity
before exporting the file (it never mints a second identity to change
the password); the device export sheet offers the same choices.
Restore, archive restore, device linking, renewal, nickname signing,
and the headless certificate path use the certificate's actual secret
kind. The CLI preserves byte-exact password file contents. The file-only
import screen receives the same screenshot protection as the export
screen, and the primary secure default remains unchanged.

Verification:
- Rust native rewrap test covers all three modes, exact password bytes,
  wrong secret, mode tampering, excessive KDF cost, same owner, and
  continued validity of previous copies.
- 71 focused Dart/widget regressions passed; analyzer clean.
- Native-backed app restore test proved password and file-only
  certificates provision the identity they name (73 combined
  native/widget tests before the additional policy checks).
- C header and Dart ABI regenerated; matched macOS native library
  loaded successfully. New native commit `c172ed80`.

Full physical-device UI and release qualification will follow together
with the media-library work; no release has been published at this stage.
