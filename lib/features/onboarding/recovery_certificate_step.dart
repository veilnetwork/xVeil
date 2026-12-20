// The recovery certificate, offered while the phrase is still on screen.
//
// It used to be offered AFTER onboarding finished: the router pushed the
// devices screen with `recovery=1`, and that sheet asked the person to type
// their 24-word phrase back in — a phrase they had written on paper thirty
// seconds earlier and now had to re-enter into a field that shows dots. Two
// things followed. The step reads as an interrogation rather than part of
// making an identity, and a phrase that arrives by paste with a newline in it
// is simply the wrong key, refused with no reason given.
//
// Here the phrase is in hand. Nothing is asked for, and nothing can be
// mistyped: the ceremony already generated these words and is showing them.
//
// WHAT THE PHRASE DOES AND DOES NOT DETERMINE. The 24 words decide the
// ed25519 half of the hybrid master and NOTHING else: inside
// `hybrid512_keypair_from_ed25519_seed` the Falcon half comes from
// `falcon512::keypair()`, which is random. Measured — two credentials built
// from one phrase named two different identities:
//
//   20fbea6eb62956b5b26a4c71ce68ef1f45fe72e0b63b9b92c0b1f22341d5be56
//   ba5974ee43992bc0d3c374b3ac3a11190287d4518ed54c9c6e2848a047248f5d
//
// So a certificate minted from a credential nobody keeps names an identity
// that will never exist. The first shape of this step did exactly that, and
// the failure is silent: the file looks right and is useless on the day it is
// needed.
//
// The credential minted here is therefore the identity — it is handed back and
// stored as this install's sovereign credential before anything can lazily
// create a different one. Mint once, keep what was minted, certify that.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:veil_flutter/veil_flutter.dart' as veil;

import '../../core/ids.dart';
import '../../data/identity/veil_identity.dart' show veilGeneratePhrase;
import '../../core/secret_display.dart';
import '../../core/secure_screen.dart';
import '../../domain/sovereign_recovery.dart';
import '../../domain/recovery_certificate_export.dart';
import '../../l10n/app_localizations.dart';
import '../settings/recovery_protection_picker.dart';

/// What minting produced: the credential that IS the identity, and the pair
/// that restores it.
class MintedRecovery {
  const MintedRecovery({
    required this.credential,
    required this.certificate,
    required this.code,
    required this.nodeId,
    this.protection = RecoveryProtection.code,
  });

  /// The XVSB bundle. It must be stored as this install's sovereign
  /// credential, or the certificate beside it names an identity nobody has.
  final Uint8List credential;

  /// The `xveil-recovery:v1:` text form — what is written to the file, and
  /// what the import path parses.
  final String certificate;

  /// The independent 256-bit code that unlocks it. Never written into the
  /// same file: the pair is the whole capability.
  final String code;

  final NodeId nodeId;
  final RecoveryProtection protection;
}

/// Re-wrap the identity already minted by this ceremony, never mint a
/// second sovereign key merely because the user changes the protection.
MintedRecovery rewrapMintedRecovery(
  MintedRecovery original, {
  required String currentSecret,
  required bool keepBundle,
  required RecoveryProtection protection,
  required String password,
}) {
  final secret = switch (protection) {
    RecoveryProtection.code => veil.generateSovereignRecoveryCode(),
    RecoveryProtection.password => password,
    RecoveryProtection.fileOnly => recoveryFileOnlyConfirmation,
  };
  final bytes = veil.exportSovereignRecoveryCertificate(
    original.credential,
    currentSecret,
    secret,
    protection: protection.wire,
  );
  final certificate = SovereignRecoveryCertificate.fromBytes(bytes);
  if (certificate.nodeId != original.nodeId) {
    throw StateError('identity changed during rewrap');
  }
  return MintedRecovery(
    credential: keepBundle ? original.credential : bytes,
    certificate: certificate.toText(),
    code: secret,
    nodeId: certificate.nodeId,
    protection: protection,
  );
}

/// Mint a certificate and its code from the phrase, with no container in play.
///
/// Separate from the widget because it is the part worth testing and the part
/// that must not drift: the credential it returns becomes the identity, and
/// certifying a DIFFERENT credential than the one that is kept is the defect
/// this function exists to make impossible to write by accident.
MintedRecovery mintRecoveryFromPhrase(String phrase) {
  final bundle = veil.createHybrid512SovereignBundle(phrase);
  final code = veil.generateSovereignRecoveryCode();
  final bytes = veil.exportSovereignRecoveryCertificate(bundle, phrase, code);
  final certificate = SovereignRecoveryCertificate.fromBytes(bytes);
  return MintedRecovery(
    credential: bundle,
    certificate: certificate.toText(),
    code: code,
    nodeId: certificate.nodeId,
  );
}

/// Mint an identity whose ONLY secret is its recovery code.
///
/// The words are generated here, used to build the master, and dropped before
/// this returns. They are never shown and never stored, because they were
/// never a backup: the Falcon half of the master is random, so the phrase
/// alone restores a different identity — measured, twice, and reported from
/// the field as "зачем теперь 24 слова записывать при создании личности?".
/// Writing down a secret that cannot restore anything is worse than writing
/// down nothing: it is a backup someone believes in.
///
/// THE CREDENTIAL KEPT IS THE CERTIFICATE, not the bundle the words wrap. An
/// XVSB is opened by the phrase, and nobody will have the phrase — a container
/// holding one would be an identity whose secret does not exist. The XVRC is
/// opened by the code, which is the one thing the person walks away with, and
/// it names the same node id: `export_recovery_certificate` preserves the full
/// public key, so this is a re-wrapping and not a second identity.
///
/// The code therefore becomes the secret for everything afterwards — linking a
/// device, claiming a nickname, restoring from an archive, reissuing this
/// certificate. One secret, one file, and no question about which of two
/// things is the backup.
MintedRecovery mintSovereignIdentity({
  String? Function() generatePhrase = veilGeneratePhrase,
}) {
  final phrase = generatePhrase();
  if (phrase == null || phrase.isEmpty) {
    // FAIL CLOSED, exactly as the words step did. An identity minted without
    // the native generator is one nothing can restore.
    throw StateError('no phrase generator: refusing to mint an identity');
  }
  final bundle = veil.createHybrid512SovereignBundle(phrase);
  final code = veil.generateSovereignRecoveryCode();
  final bytes = veil.exportSovereignRecoveryCertificate(bundle, phrase, code);
  final certificate = SovereignRecoveryCertificate.fromBytes(bytes);
  return MintedRecovery(
    // The XVRC, deliberately. See above.
    credential: Uint8List.fromList(bytes),
    certificate: certificate.toText(),
    code: code,
    nodeId: certificate.nodeId,
  );
}

/// The ceremony step: say what the three things are, make the pair, let it be
/// saved — and let it be declined, saying where to go instead.
class RecoveryCertificateStep extends StatefulWidget {
  const RecoveryCertificateStep({
    super.key,
    this.phrase = '',
    required this.onDone,
    this.already,
    this.alreadySaved = false,
    this.onMinted,
    this.mint = mintRecoveryFromPhrase,
    this.mintFresh = mintSovereignIdentity,
    this.save,
  });

  /// The words the previous step displayed, if there were any.
  ///
  /// Empty is the ORDINARY case now: creating an identity no longer shows
  /// words, because words that restore a different identity are not a backup.
  /// Empty means mint a fresh identity here, whose only secret is its code.
  final String phrase;

  /// Leaves the step.
  ///
  /// `saved` is whether a copy of the certificate actually reached a file —
  /// verified by desktop readback or a completed mobile document export — so
  /// the standing reminder can stay up for someone who declined.
  ///
  /// `credential` is what was minted, or null if nothing was. It must be
  /// stored as this install's sovereign credential: minting again would draw a
  /// different Falcon half and rename the identity, leaving the certificate
  /// just saved pointing at nobody.
  final void Function({required bool saved, Uint8List? credential}) onDone;

  /// A mint from an earlier visit to this step, so stepping back and forward
  /// does not silently rename the identity under a certificate already saved.
  final MintedRecovery? already;

  /// A previous visit saved [already] to a file. Returning to this step must
  /// retain that confirmation instead of treating the same file as unsaved.
  final bool alreadySaved;

  /// Told the moment a mint exists, not on the way out.
  ///
  /// The credential IS the identity from that instant, and someone who backs
  /// out of the ceremony here and returns must meet the same one. Reporting it
  /// only via [onDone] would lose it on every route that is not "done".
  final void Function(MintedRecovery minted)? onMinted;

  /// Injectable so a widget test can exercise the screen without the native
  /// library, which is not loaded in the test host.
  final MintedRecovery Function(String phrase) mint;

  /// The same, for the path that has no phrase to mint from.
  final MintedRecovery Function() mintFresh;

  /// Writes the certificate out and answers whether it actually landed.
  ///
  /// Injectable for the same reason the mint is: the real one opens a file
  /// dialog and touches the disk, and neither exists under `flutter test`.
  /// Null means the real one.
  final Future<bool> Function(String certificate, String suggestedName)? save;

  @override
  State<RecoveryCertificateStep> createState() =>
      _RecoveryCertificateStepState();
}

class _RecoveryCertificateStepState extends State<RecoveryCertificateStep> {
  late MintedRecovery? _minted = widget.already;
  late RecoveryProtection _protection =
      widget.already?.protection ?? RecoveryProtection.code;
  final _password = TextEditingController();
  final _confirmation = TextEditingController();
  bool _fileAccepted = false;
  bool _busy = false;
  bool _failed = false;
  late bool _saved = widget.alreadySaved;

  /// The certificate left this screen on the clipboard.
  ///
  /// Separate from [_saved] on purpose. Copying is how a great many people
  /// keep a secret — into a password manager, into a note — and reported from
  /// the field as the gap this gate had: "скопировал сертификат и не пускает
  /// дальше, пустило только если сохранить". So it opens the way on.
  ///
  /// It does NOT become `saved`, because this clipboard clears itself in
  /// forty-five seconds. The app cannot see where the paste landed, and
  /// claiming a durable copy it has no evidence of would retire the one
  /// standing reminder that says otherwise.
  bool _copied = false;

  /// Whether the pair has left this screen at all, by either route.
  bool get _kept => _saved || _copied;
  bool _nagged = false;

  /// Nothing came before this step: the identity is made HERE, and its code is
  /// the only secret that will ever open it.
  bool get _fresh => widget.phrase.isEmpty;

  @override
  void dispose() {
    _password.clear();
    _password.dispose();
    _confirmation.clear();
    _confirmation.dispose();
    super.dispose();
  }

  Widget _details(AppL10n l, MintedRecovery minted) => ExpansionTile(
    key: const ValueKey('onboarding-certificate-details'),
    title: Text(l.onboardRecoveryCertificateDetails),
    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    onExpansionChanged: (open) {
      if (open && _fresh && _dirty && _valid) unawaited(_changeProtection());
    },
    children: _dirty
        ? const []
        : [
            Text('${l.nodeIdLabel}: ${minted.nodeId.hex}'),
            const SizedBox(height: 12),
            SecretText(minted.certificate, fontSize: 10),
            SecretCopyButton(
              label: l.devicesCopyCertificate,
              value: () => minted.certificate,
              copiedMessage: l.devicesCertificateCopiedClears,
              onCopied: () {
                if (!mounted || _dirty || _minted != minted) return;
                setState(() {
                  _copied = true;
                  _password.clear();
                  _confirmation.clear();
                });
              },
            ),
          ],
  );

  bool get _valid => validRecoveryProtection(
    _protection,
    _password.text,
    _confirmation.text,
    _fileAccepted,
  );

  bool get _dirty =>
      _minted?.protection != _protection ||
      (_fresh &&
          !_kept &&
          _protection == RecoveryProtection.password &&
          (_password.text != _minted?.code || !_valid));

  Widget _codeChoice(AppL10n l) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(l.onboardRestoreCodeLabel, style: textTheme(context).titleMedium),
      const SizedBox(height: 8),
      SegmentedButton<RecoveryProtection>(
        showSelectedIcon: false,
        segments: [
          ButtonSegment(
            value: RecoveryProtection.code,
            label: Text(l.onboardCodeRandom),
          ),
          ButtonSegment(
            value: RecoveryProtection.password,
            label: Text(l.onboardCodeCustom),
          ),
          ButtonSegment(
            value: RecoveryProtection.fileOnly,
            label: Text(l.onboardCodeNone),
          ),
        ],
        selected: {_protection},
        onSelectionChanged: _busy
            ? null
            : (values) {
                setState(() {
                  _protection = values.single;
                  _fileAccepted = false;
                  _nagged = _failed = false;
                  _password.clear();
                  _confirmation.clear();
                });
                if (_protection == RecoveryProtection.code && _dirty) {
                  unawaited(_changeProtection());
                }
              },
      ),
      const SizedBox(height: 12),
      if (_protection == RecoveryProtection.password) ...[
        Text(l.onboardCodeRules),
        for (final confirm in [false, true]) ...[
          const SizedBox(height: 12),
          TextField(
            enabled: !_busy,
            controller: confirm ? _confirmation : _password,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: confirm
                  ? l.onboardCodeRepeat
                  : l.onboardRestoreCodeLabel,
              errorText:
                  confirm &&
                      _confirmation.text.isNotEmpty &&
                      _confirmation.text != _password.text
                  ? l.onboardCodeMismatch
                  : null,
            ),
            onChanged: (_) => setState(() => _failed = false),
          ),
        ],
      ] else if (_protection == RecoveryProtection.fileOnly) ...[
        Text(
          l.recoveryFileOnlyRisk,
          style: TextStyle(color: Theme.of(context).colorScheme.error),
        ),
        CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(l.recoveryFileOnlyAccept),
          value: _fileAccepted,
          onChanged: _busy
              ? null
              : (v) => setState(() => _fileAccepted = v == true),
        ),
      ],
    ],
  );

  Future<void> _changeProtection() async {
    final minted = _minted;
    if (minted == null ||
        _busy ||
        _kept ||
        !validRecoveryProtection(
          _protection,
          _password.text,
          _confirmation.text,
          _fileAccepted,
        )) {
      return;
    }
    final password = _password.text;
    if (!_fresh) {
      _password.clear();
      _confirmation.clear();
    }
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      await Future<void>.delayed(Duration.zero);
      if (!mounted) return;
      final replacement = rewrapMintedRecovery(
        minted,
        currentSecret: _fresh ? minted.code : widget.phrase,
        keepBundle: !_fresh,
        protection: _protection,
        password: password,
      );
      if (!mounted) return;
      widget.onMinted?.call(replacement);
      setState(() {
        _minted = replacement;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void initState() {
    super.initState();
    // Minted on arrival rather than behind a button. On the phrase path the
    // button asked "do you also want a certificate"; here the certificate IS
    // the identity, and a screen that waits to be asked would be asking
    // whether to finish creating it.
    if (_fresh && _minted == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_create());
      });
    }
  }

  Future<void> _create() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      // Two Argon2 passes on this isolate. The progress bar below is up
      // before it starts, for the same reason the finish step paints a frame
      // before creating the container: a second of a frozen window reads as a
      // crash.
      await Future<void>.delayed(Duration.zero);
      final minted = _fresh ? widget.mintFresh() : widget.mint(widget.phrase);
      widget.onMinted?.call(minted);
      if (!mounted) return;
      setState(() => _minted = minted);
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Write the certificate out. The CODE is deliberately not in the file: the
  /// two together reconstruct the identity, so a backup carrying both is a
  /// backup of the whole capability.
  Future<void> _save() async {
    if (_busy) return;
    if (_fresh && !_kept) {
      if (!_valid) return;
      if (_dirty) await _changeProtection();
      if (!mounted || _dirty) return;
    }
    final minted = _minted;
    if (minted == null || _busy || minted.protection != _protection) return;
    final suggested =
        'xveil-recovery-${minted.nodeId.hex.substring(0, 8)}.xvrc';
    setState(() {
      _busy = true;
      _failed = false;
    });
    try {
      final landed = await (widget.save ?? saveRecoveryCertificateToFile)(
        minted.certificate,
        suggested,
      );
      if (!mounted) return;
      // Choosing no destination is not a failure — it is a person closing a
      // dialog, and calling that "could not save" teaches them to distrust
      // the message that matters.
      if (landed) {
        setState(() {
          _saved = true;
          _password.clear();
          _confirmation.clear();
        });
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Leaving with a certificate on screen and none on disk is the one case
  /// worth interrupting: the pair exists nowhere else and is gone with this
  /// widget. Said once — a second press goes through, because it is their
  /// identity and their decision.
  void _continue() {
    if (_minted != null && _minted!.protection != _protection) return;
    // FAIL CLOSED on the create path. There is no phrase behind this identity
    // and no second copy anywhere: leaving here without the file on disk is
    // creating an identity that nothing can restore, and a person cannot make
    // that choice knowingly on the strength of one warning they have not read
    // yet. The phrase path keeps its single nag — those people still hold
    // words that open their credential.
    if (_fresh && !_kept) {
      setState(() => _nagged = true);
      return;
    }
    if (_minted != null && !_kept && !_nagged) {
      setState(() => _nagged = true);
      return;
    }
    widget.onDone(saved: _saved, credential: _minted?.credential);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final scheme = Theme.of(context).colorScheme;
    final minted = _minted;
    // The one screen in onboarding that can show a whole recovery capability
    // at once. Same guard as the settings sheet, for the same reason: a
    // screen recording of it reconstructs the signer.
    return SecureScreenGuard(
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _fresh ? l.onboardCertFreshTitle : l.onboardCertTitle,
              style: textTheme(context).headlineSmall,
            ),
            const SizedBox(height: 12),
            if (_fresh)
              Text(
                l.onboardCertFreshWhy,
                style: textTheme(
                  context,
                ).bodyLarge?.copyWith(fontWeight: FontWeight.w600),
              )
            else
              ExpansionTile(
                title: Text(l.onboardRecoveryWhy),
                children: [Text(l.onboardCertWhy)],
              ),
            const SizedBox(height: 16),
            // No phrase line on the create path: there is no phrase. Leaving
            // it in would describe a secret this person does not have and will
            // never be given, which is the confusion this change removes.
            if (!_fresh) ...[
              _Role(
                icon: Icons.article_outlined,
                text: l.onboardCertRolePhrase,
              ),
              _Role(
                icon: Icons.description_outlined,
                text: l.onboardCertRoleFile,
              ),
              _Role(icon: Icons.key_outlined, text: l.onboardCertRoleCode),
              const SizedBox(height: 16),
            ],
            // Minting is automatic on the create path, so the only thing that
            // belongs here while it runs is the progress bar below.
            if (minted == null) ...[
              // Minting is automatic on the create path, so while it runs the
              // only thing that belongs here is the progress bar below.
              if (!_fresh)
                FilledButton.icon(
                  onPressed: _busy ? null : _create,
                  icon: const Icon(Icons.verified_user_outlined),
                  label: Text(l.onboardCertCreate),
                ),
              if (!_fresh) ...[
                const SizedBox(height: 8),
                // No way past on the create path: declining would leave an
                // identity nothing can restore, which is not a choice this
                // screen is entitled to offer.
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => widget.onDone(
                          saved: false,
                          credential: _minted?.credential,
                        ),
                  child: Text(l.onboardCertSkip),
                ),
                const SizedBox(height: 8),
                Text(l.onboardCertLater, style: textTheme(context).bodySmall),
              ],
            ] else ...[
              if (_fresh) ...[
                if (!_kept) _codeChoice(l),
                if (_protection == RecoveryProtection.code && !_dirty) ...[
                  if (_kept)
                    Text(
                      l.devicesRecoveryCode,
                      style: textTheme(context).titleMedium,
                    ),
                  SecretText(minted.code),
                  SecretCopyButton(
                    label: l.devicesCopyCode,
                    value: () => minted.code,
                    copiedMessage: l.devicesCodeCopiedClears,
                  ),
                  Text(
                    l.onboardRecoveryCodeOnlyNow,
                    style: textTheme(context).bodySmall,
                  ),
                ] else if (_kept)
                  Text(
                    _protection == RecoveryProtection.password
                        ? l.onboardCodeSaved
                        : l.recoveryFileOnlySaved,
                  ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _busy || (!_kept && !_valid) ? null : _save,
                  icon: Icon(
                    _saved ? Icons.check_circle_outline : Icons.save_alt,
                  ),
                  label: Text(
                    defaultTargetPlatform == TargetPlatform.macOS
                        ? l.devicesSaveCertificateInFolder
                        : l.devicesSaveCertificate,
                  ),
                ),
                if (_kept || _valid) _details(l, minted),
                if (_nagged && !_kept)
                  Text(
                    l.onboardCertFreshMustSave,
                    style: TextStyle(color: scheme.error),
                  ),
                const SizedBox(height: 8),
                FilledButton(
                  onPressed: _busy || !_kept ? null : _continue,
                  child: Text(l.onboardCertContinue),
                ),
              ] else ...[
                if (!_kept) ...[
                  RecoveryProtectionPicker(
                    protection: _protection,
                    onProtectionChanged: (value) => setState(() {
                      _protection = value;
                      _fileAccepted = false;
                      _password.clear();
                      _confirmation.clear();
                    }),
                    password: _password,
                    confirmation: _confirmation,
                    accepted: _fileAccepted,
                    onAccepted: (value) =>
                        setState(() => _fileAccepted = value),
                    onPasswordChanged: () => setState(() {}),
                    enabled: !_busy,
                    collectSecret: minted.protection != _protection,
                  ),
                  if (minted.protection != _protection)
                    FilledButton(
                      onPressed:
                          !_busy &&
                              validRecoveryProtection(
                                _protection,
                                _password.text,
                                _confirmation.text,
                                _fileAccepted,
                              )
                          ? _changeProtection
                          : null,
                      child: Text(l.recoveryApplyProtection),
                    ),
                  const SizedBox(height: 12),
                ],
                if (minted.protection == _protection) ...[
                  Text(
                    minted.protection == RecoveryProtection.code
                        ? l.devicesCertificateWarning
                        : minted.protection == RecoveryProtection.password
                        ? l.recoveryPasswordSaved
                        : l.recoveryFileOnlyRisk,
                    style: TextStyle(color: scheme.error),
                  ),
                  const SizedBox(height: 12),
                  _details(l, minted),
                  FilledButton.icon(
                    onPressed: _busy ? null : _save,
                    icon: const Icon(Icons.save_alt),
                    label: Text(
                      defaultTargetPlatform == TargetPlatform.macOS
                          ? l.devicesSaveCertificateInFolder
                          : l.devicesSaveCertificate,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (minted.protection == RecoveryProtection.code) ...[
                    Text(
                      l.devicesRecoveryCode,
                      style: textTheme(context).titleSmall,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      l.onboardRecoveryCodeOnlyNow,
                      style: const TextStyle(
                        color: Color(0xffff1744),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    SecretText(minted.code),
                    SecretCopyButton(
                      label: l.devicesCopyCode,
                      value: () => minted.code,
                      copiedMessage: l.devicesCodeCopiedClears,
                    ),
                  ] else
                    Text(
                      minted.protection == RecoveryProtection.password
                          ? l.recoveryPasswordSaved
                          : l.recoveryFileOnlySaved,
                    ),
                  const SizedBox(height: 12),
                  if (_nagged && !_kept)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        _fresh
                            ? l.onboardCertFreshMustSave
                            : l.onboardCertNotSavedYet,
                        style: TextStyle(color: scheme.error),
                      ),
                    ),
                  FilledButton(
                    onPressed: _busy ? null : _continue,
                    child: Text(l.onboardCertContinue),
                  ),
                ],
              ],
            ],
            if (_busy)
              const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator(),
              ),
            if (_failed)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  // The create path has no "later": this step does not let
                  // anyone past, so telling them to make one in Settings later
                  // describes a door that is not there.
                  _fresh ? l.onboardCertFreshFailed : l.onboardCertFailed,
                  style: TextStyle(color: scheme.error),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

TextTheme textTheme(BuildContext context) => Theme.of(context).textTheme;

class _Role extends StatelessWidget {
  const _Role({required this.icon, required this.text});
  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: Theme.of(context).colorScheme.outline),
        const SizedBox(width: 10),
        Expanded(child: Text(text)),
      ],
    ),
  );
}
