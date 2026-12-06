// Taking an identity out of a transfer archive, before there is one.
//
// The export screen promises this in as many words — "a clean install becomes
// this device from one archive, without the recovery phrase" — and the app had
// no way to keep the promise. An identity-bearing archive is applied only when
// the device holds no identity and no node config, which is true strictly
// before setup finishes; and the importer lived only in Settings, which needs
// a finished setup to open. Two ends of a circle, with the person outside it.
//
// WHY THIS STEP ONLY TAKES THE IDENTITY. The rest of the archive — the
// conversations, the files, the settings — is applied by the device-sync
// appliers, and those are registered by the group service, which needs a
// signer, which needs an identity. So the merge genuinely cannot run before
// the identity exists; the order is not a preference. This step therefore does
// the half that must come first, and the ordinary importer does the half that
// must come second, from the same file.
//
// No file is read here. Real IO inside `testWidgets` does not fail, it hangs,
// so the reading is the caller's and this widget is handed what was read.

import 'dart:io';
import 'dart:typed_data';
import '../../domain/sovereign_secret.dart';

import 'package:flutter/material.dart';

import '../../core/log.dart';
import '../../core/ids.dart';
import '../../data/node/identity_config_fields.dart';
import '../../data/transport/bootstrap_invite.dart';
import '../../data/node/sovereign_identity_material.dart'
    show isRecoveryCertificate, sovereignCredentialKindOf;
import '../../domain/data_transfer.dart';
import '../common/archive_error_text.dart';
import '../common/shown_cause.dart';
import 'credential_check.dart';
import '../../l10n/app_localizations.dart';

/// What an archive says about itself, as far as this step needs it.
class ArchivePreview {
  const ArchivePreview({
    required this.nodeIdHex,
    required this.createdMs,
    required this.includesIdentity,
    required this.sealed,
    required this.identityToml,
    this.credential,
  });

  final String nodeIdHex;
  final int createdMs;
  final bool includesIdentity;

  /// Whether it was written under a password.
  final bool sealed;

  /// The node config it carries, or null when it carries none. Read by the
  /// caller, which owns the file.
  final String? identityToml;

  /// The transport address encoded in the archived configuration. A
  /// malformed config cannot establish an identity, even in a legacy archive.
  String? get deviceNodeIdHex {
    final config = identityToml;
    if (config == null) return null;
    final fields = identityConfigFields(config);
    if (fields == null) return null;
    return BootstrapInvite(
      publicKey: fields.publicKey,
      nonce: fields.nonce,
      algo: fields.algo,
    ).nodeId.hex;
  }

  /// Only a verified device address can be used for a legacy restore. If the
  /// archive names another address, its missing credential was essential.
  bool get identityDescriptionMismatch {
    if (!includesIdentity) return false;
    final device = deviceNodeIdHex;
    return device == null || (credential == null && device != nodeIdHex);
  }

  /// Older exporters used the transport id in the archive header. The
  /// credential is authoritative once opened, but a header naming neither
  /// it nor this device's key indicates inconsistent recovery data.
  bool matchesCredentialOwner(NodeId owner) =>
      deviceNodeIdHex != null &&
      (owner.hex == nodeIdHex || deviceNodeIdHex == nodeIdHex);

  /// The sovereign credential it carries, still encrypted.
  ///
  /// This is the half that is actually the identity. Null for every archive
  /// written before the exporter carried one — those restore the transport
  /// key and nothing else, which is exactly the report this field exists to
  /// answer: "восстановилась другая личность (другой node_id)".
  final Uint8List? credential;

  /// Which secret opens [credential] — decided by its own magic, not by what
  /// the screen assumes. An XVSB was wrapped under the 24 words; an XVRC was
  /// re-wrapped under a high-entropy code precisely so the words do not open
  /// it. Asking for the wrong one fails on a perfectly good archive.
  bool get credentialIsCertificate =>
      credential != null && isRecoveryCertificate(credential!);
  String? get credentialKind => sovereignCredentialKindOf(credential);
}

/// Picks an archive, reads its header and its identity, or reports why not.
typedef ArchiveOpener =
    Future<ArchivePreview?> Function({
      required String? password,
      bool reuseLast,
    });

class ArchiveRestoreStep extends StatefulWidget {
  const ArchiveRestoreStep({
    super.key,
    required this.open,
    required this.onIdentity,
    this.check = nativeCredentialOwner,
  });

  /// Asks for a file and reads it. Null means nothing was chosen. Throwing
  /// means it could not be read as an archive, which this step reports rather
  /// than swallows.
  final ArchiveOpener open;

  /// What the archive carried, and the secret that opens the credential.
  ///
  /// Both halves, because they are two different keys doing two different
  /// jobs: the node config is what a peer authenticates against, the
  /// credential is what the identity is NAMED by. The ceremony stores both
  /// before the node boots, which is the whole point of doing this here.
  final void Function(String identityToml, Uint8List? credential, String secret)
  onIdentity;

  /// Proves the secret before the install commits to it.
  final CredentialOwnerCheck check;

  @override
  State<ArchiveRestoreStep> createState() => _ArchiveRestoreStepState();
}

class _ArchiveRestoreStepState extends State<ArchiveRestoreStep> {
  final _password = TextEditingController();
  ArchivePreview? _preview;
  bool _bad = false;

  /// Why it would not open, shown under the plain refusal.
  String? _badReason;

  /// The secret that opens the archive's credential — the 24 words, or the
  /// certificate's own code. Not the archive password: that one unwraps the
  /// FILE, this one unwraps the identity inside it, and they are different
  /// secrets protecting different things.
  final _secret = TextEditingController();
  bool _secretRefused = false;
  bool _identityMismatch = false;
  bool _checking = false;
  bool _needsPassword = false;
  bool _busy = false;

  @override
  void dispose() {
    _password.clear();
    _password.dispose();
    _secret.clear();
    _secret.dispose();
    super.dispose();
  }

  Future<void> _choose({bool reuseLast = false}) async {
    if (_busy || _checking) return;
    if (!reuseLast) {
      _password.clear();
      _secret.clear();
    }
    final password = _password.text.isEmpty ? null : _password.text;
    setState(() {
      _busy = true;
      _bad = false;
      _badReason = null;
      _secretRefused = false;
      _identityMismatch = false;
    });
    try {
      // THE FILE FIRST, THE PASSWORD ONLY IF IT HAS ONE.
      //
      // The password box used to stand above the picker and be asked of
      // everyone, including the majority whose archive is not sealed —
      // reported as "когда восстанавливаю личность из архива без пароля, то
      // мне всегда предлагается ввести пароль". An archive says whether it is
      // sealed; asking it is better than asking the person.
      final preview = await widget.open(
        password: password,
        reuseLast: reuseLast,
      );
      if (!mounted) return;
      setState(() {
        _preview = preview;
        // A sealed archive whose password has not been typed yet is not a
        // broken file. Saying so, rather than "damaged", is the difference
        // between someone typing their password and someone giving up.
        _needsPassword =
            preview != null &&
            preview.sealed &&
            preview.includesIdentity &&
            password == null;
      });
    } catch (e) {
      // WHAT WENT WRONG, not just that something did.
      //
      // Reported from the field: an archive that this app's own reader opens
      // correctly — header parsed, identity extracted, 883 bytes of it — was
      // refused here as "damaged". So the failure is not in the parsing, and
      // "damaged" was the only thing anyone could see. A single opaque
      // sentence is the reason that report could not be acted on.
      //
      // Show the selected path for a typed read failure. Unexpected errors
      // may include identifiers unrelated to the selected archive.
      devLog(() => 'xVeil[onboard-archive]: open failed (${e.runtimeType})');
      if (mounted) {
        final l = AppL10n.of(context);
        final badPassword =
            e is TransferException && e.failure == TransferFailure.badPassword;
        setState(() {
          if (!badPassword) _preview = null;
          _needsPassword = badPassword;
          _bad =
              e is! TransferException &&
              e is! TransferReadFailure &&
              e is! FileSystemException;
          _badReason = switch (e) {
            TransferException(:final failure) => archiveFailureText(l, failure),
            TransferReadFailure(:final error) => archiveReadFailureText(
              l,
              error,
            ),
            final FileSystemException error => archiveReadFailureText(l, error),
            _ => shownCause(e, kind: 'onboard-archive-open'),
          };
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _take(ArchivePreview preview) async {
    if (_busy ||
        _checking ||
        _identityMismatch ||
        !identical(preview, _preview) ||
        preview.identityDescriptionMismatch) {
      return;
    }
    final credential = preview.credential;
    if (credential == null) {
      // An older archive can restore its own device address, but only when
      // that actually equals the address the archive named.
      widget.onIdentity(preview.identityToml!, null, '');
      return;
    }
    setState(() {
      _checking = true;
      _secretRefused = false;
    });
    // THE SHARED NORMALIZER, not a bare trim.
    //
    // Every other way of entering this secret folds case and runs the words
    // together on single spaces before the byte-based KDF sees them; this one
    // only trimmed the ends. So the same twenty-four words, typed with a line
    // break where they were written down or with the capitals a keyboard puts
    // on them, hashed to different bytes and were refused — on a perfectly
    // good archive, with the message reserved for a wrong secret (report27
    // X20). A recovery CODE is left exactly as typed: it is base64url, where
    // case is content.
    final secret = normalizeSovereignSecret(
      _secret.text,
      isRecoveryCode: preview.credentialIsCertificate,
      credentialKind: preview.credentialKind,
    );
    try {
      NodeId? owner;
      try {
        owner = await widget.check(credential, secret);
      } catch (e) {
        devLog(
          () => 'xVeil[restore]: credential check failed (${e.runtimeType})',
        );
      }
      if (!mounted || !identical(preview, _preview)) return;
      if (owner == null) {
        setState(() => _secretRefused = true);
        return;
      }
      if (!preview.matchesCredentialOwner(owner)) {
        setState(() => _identityMismatch = true);
        return;
      }
      if (owner.hex != preview.nodeIdHex) {
        // Legacy device-addressed headers are ambiguous. Do not silently
        // substitute the sovereign address: show the authenticated address
        // and let the person confirm it is the identity they want.
        final l = AppL10n.of(context);
        final accepted = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: Text(l.onboardArchiveTitle),
            content: SelectableText(l.onboardArchiveLegacyOwner(owner!.hex)),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(l.actionCancel),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: Text(l.actionContinue),
              ),
            ],
          ),
        );
        if (accepted != true || !mounted || !identical(preview, _preview)) {
          return;
        }
      }
      widget.onIdentity(preview.identityToml!, credential, secret);
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    final preview = _preview;
    final mismatch =
        _identityMismatch ||
        (preview != null &&
            !_needsPassword &&
            preview.identityDescriptionMismatch);
    final usable =
        !mismatch &&
        preview != null &&
        !_needsPassword &&
        preview.includesIdentity &&
        (preview.identityToml ?? '').isNotEmpty &&
        // An archive that carries the credential cannot be taken without the
        // secret that opens it. Taking the node config alone is exactly the
        // half-restore this step exists to stop.
        (preview.credential == null ||
            isFileOnlyCredentialKind(preview.credentialKind) ||
            _secret.text.isNotEmpty);
    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            l.onboardArchiveTitle,
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 12),
          Text(l.onboardArchiveBody),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _busy || _checking ? null : () => _choose(),
            icon: const Icon(Icons.folder_open),
            label: Text(l.onboardArchivePick),
          ),
          // Only for an archive that turned out to be sealed, and it re-reads
          // the file already chosen rather than sending anyone back through
          // the dialog.
          if (_needsPassword) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              enabled: !_busy,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              onChanged: (_) => setState(() {}),
              onSubmitted: _busy ? null : (_) => _choose(reuseLast: true),
              decoration: InputDecoration(
                labelText: l.onboardArchivePasswordLabel,
              ),
            ),
            const SizedBox(height: 8),
            FilledButton.tonal(
              onPressed: _busy || _password.text.isEmpty
                  ? null
                  : () => _choose(reuseLast: true),
              child: Text(l.onboardArchiveUnlock),
            ),
          ],
          if (preview != null) ...[
            const SizedBox(height: 8),
            Text(
              l.onboardArchiveChosen(
                // Clipped, not assumed to be 64 characters. The header is
                // written by whoever made the file, and a short id there must
                // not take the screen down before it can say what is wrong
                // with the archive.
                preview.nodeIdHex.length <= 16
                    ? preview.nodeIdHex
                    : preview.nodeIdHex.substring(0, 16),
                DateTime.fromMillisecondsSinceEpoch(
                  preview.createdMs,
                ).toLocal().toString().split('.').first,
              ),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            // A legacy archive may contain only a transport key. A matching
            // header is necessary, but an old device-addressed header alone
            // cannot prove that there was no separate sovereign identity.
            if (preview.includesIdentity &&
                !_needsPassword &&
                !mismatch &&
                preview.credential == null) ...[
              const SizedBox(height: 8),
              Text(
                l.onboardArchiveNoCredential,
                style: TextStyle(color: scheme.error),
              ),
            ],
            // An archive without an identity is not a failure of this file — it
            // is the wrong door. Say which door, rather than refusing flatly.
            if (!preview.includesIdentity) ...[
              const SizedBox(height: 8),
              Text(
                l.onboardArchiveNoIdentity,
                style: TextStyle(color: scheme.error),
              ),
            ],
          ],

          if (mismatch) ...[
            const SizedBox(height: 8),
            Text(
              l.onboardArchiveIdentityMismatch,
              style: TextStyle(color: scheme.error),
            ),
          ],
          if (_bad) ...[
            const SizedBox(height: 8),
            Text(l.onboardArchiveBad, style: TextStyle(color: scheme.error)),
          ],
          if (_badReason != null) ...[
            const SizedBox(height: 4),
            Text(_badReason!, style: Theme.of(context).textTheme.bodySmall),
          ],
          if (preview?.credential != null) ...[
            const SizedBox(height: 16),
            // WHICH secret, named by the credential rather than guessed. An
            // XVRC is opened by its code and an XVSB by the words, and asking
            // for the wrong one fails on a perfectly good archive.
            if (isFileOnlyCredentialKind(preview!.credentialKind))
              Text(l.recoveryFileOnlyRisk)
            else
              TextField(
                controller: _secret,
                enabled: !_checking && !_busy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                onChanged: (_) => setState(() => _secretRefused = false),
                decoration: InputDecoration(
                  labelText: isPasswordCredentialKind(preview.credentialKind)
                      ? l.recoveryPasswordLabel
                      : preview.credentialIsCertificate
                      ? l.onboardRestoreCodeLabel
                      : l.onboardArchiveSecretPhrase,
                  helperText: l.onboardArchiveSecretWhy,
                  helperMaxLines: 3,
                ),
              ),
            if (_secretRefused) ...[
              const SizedBox(height: 8),
              Text(
                l.onboardRestoreCodeRefused,
                style: TextStyle(color: scheme.error),
              ),
            ],
          ],
          const SizedBox(height: 16),
          // Said BEFORE the step is taken, not after. Someone who presses the
          // button is gone from here, and a sentence shown to a screen they
          // have already left explains nothing — least of all where the
          // conversations they came for have gone.
          Text(
            l.onboardArchiveMergeLater,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: usable && !_busy && !_checking
                ? () => _take(preview)
                : null,
            child: Text(l.onboardArchiveContinue),
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: LinearProgressIndicator(),
            ),
        ],
      ),
    );
  }
}
