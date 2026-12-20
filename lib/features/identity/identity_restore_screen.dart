import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/app_localizations.dart';
import '../../routing/back_affordance.dart';
import '../../state/app_controller.dart';
import '../onboarding/certificate_restore_input.dart';

/// Restore the identity already open in this container from its certificate.
///
/// The state this answers: the container holds a recovery certificate and no
/// sovereign material, so the node refuses to boot rather than come up at an
/// address nobody the person knows holds. The home screen then reads "could not
/// verify the device certificate". Both places that explained it named an
/// action the app did not offer — the certificate input existed only in
/// onboarding and add-identity. This is that action, for the identity in hand.
///
/// Nothing is recreated: the certificate names the address, and the code opens
/// it. The person supplies the two things only they can hold.
class IdentityRestoreScreen extends ConsumerStatefulWidget {
  const IdentityRestoreScreen({super.key});

  @override
  ConsumerState<IdentityRestoreScreen> createState() =>
      _IdentityRestoreScreenState();
}

class _IdentityRestoreScreenState extends ConsumerState<IdentityRestoreScreen> {
  bool _busy = false;
  String? _error;

  Future<void> _restore(
    Uint8List certificate,
    String code,
    bool fromFile,
  ) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    var ok = false;
    try {
      ok = await ref
          .read(appControllerProvider.notifier)
          .restoreCurrentIdentityFromCertificate(
            certificate: certificate,
            code: code,
            fromFile: fromFile,
          );
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _error = ok ? null : AppL10n.of(context).identityRestoreFailed;
    });
    if (ok) goBackOrHome(context);
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: const RootedBackButton(),
        title: Text(l.identityRestoreTitle),
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(l.identityRestoreBody, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 20),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          AbsorbPointer(
            absorbing: _busy,
            child: CertificateRestoreInput(onSubmit: _restore),
          ),
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(top: 20),
              child: Center(child: CircularProgressIndicator()),
            ),
        ],
      ),
    );
  }
}
