import 'dart:convert';

import 'package:flutter/material.dart';

import '../../domain/sovereign_recovery.dart';
import '../../l10n/app_localizations.dart';

bool validRecoveryProtection(
  RecoveryProtection protection,
  String password,
  String confirmation,
  bool accepted,
) => switch (protection) {
  RecoveryProtection.code => true,
  RecoveryProtection.password =>
    password.runes.length >= 12 &&
        utf8.encode(password).length <= 256 &&
        !password.contains('\u0000') &&
        password == confirmation,
  RecoveryProtection.fileOnly => accepted,
};

class RecoveryProtectionPicker extends StatelessWidget {
  const RecoveryProtectionPicker({
    super.key,
    required this.protection,
    required this.onProtectionChanged,
    required this.password,
    required this.confirmation,
    required this.accepted,
    required this.onAccepted,
    required this.onPasswordChanged,
    this.enabled = true,
    this.collectSecret = true,
  });

  final RecoveryProtection protection;
  final ValueChanged<RecoveryProtection> onProtectionChanged;
  final TextEditingController password;
  final TextEditingController confirmation;
  final bool accepted;
  final ValueChanged<bool> onAccepted;
  final VoidCallback onPasswordChanged;
  final bool enabled;
  final bool collectSecret;

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final error = Theme.of(context).colorScheme.error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DropdownButtonFormField<RecoveryProtection>(
          initialValue: protection,
          isExpanded: true,
          decoration: InputDecoration(labelText: l.recoveryProtectionLabel),
          items: [
            DropdownMenuItem(
              value: RecoveryProtection.code,
              child: Text(l.recoveryProtectionCode),
            ),
            DropdownMenuItem(
              value: RecoveryProtection.password,
              child: Text(l.recoveryProtectionPassword),
            ),
            DropdownMenuItem(
              value: RecoveryProtection.fileOnly,
              child: Text(l.recoveryProtectionFile),
            ),
          ],
          onChanged: enabled
              ? (value) {
                  if (value != null) onProtectionChanged(value);
                }
              : null,
        ),
        if (collectSecret && protection == RecoveryProtection.password) ...[
          const SizedBox(height: 8),
          Text(l.recoveryPasswordHint),
          TextField(
            controller: password,
            enabled: enabled,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(labelText: l.recoveryPasswordLabel),
            onChanged: (_) => onPasswordChanged(),
          ),
          TextField(
            controller: confirmation,
            enabled: enabled,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(labelText: l.recoveryPasswordConfirm),
            onChanged: (_) => onPasswordChanged(),
          ),
        ],
        if (collectSecret && protection == RecoveryProtection.fileOnly) ...[
          const SizedBox(height: 8),
          Text(l.recoveryFileOnlyRisk, style: TextStyle(color: error)),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            value: accepted,
            onChanged: enabled ? (value) => onAccepted(value == true) : null,
            title: Text(l.recoveryFileOnlyAccept),
          ),
        ],
      ],
    );
  }
}
