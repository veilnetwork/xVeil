// Does this secret open this credential? Asked before anything is committed.
//
// One function for both ways an identity comes back, because the mistake it
// prevents is the same one and it was made once already: a screen that asks for
// a secret and never checks it is not asking for a secret. Any string was
// accepted where a recovery code belongs, the native refusal was swallowed
// deep in the boot, and the install came up at a brand new address without a
// word — reported from the field as "код восстановления могу ввести любой
// (первый раз ввел фразу и получил другую личность)".
//
// WHICH SECRET is decided by the credential's own magic, never by the screen.
// An XVSB was wrapped under the 24 words. An XVRC was re-wrapped under a
// high-entropy code of its own, exactly so the exported file is not openable
// by the words. Asking for the wrong one fails on a perfectly good credential,
// which is how a person concludes their backup is worthless.

import 'dart:typed_data';

import 'package:veil_flutter/veil_ffi.dart' as veil;

import '../../core/log.dart';
import '../../core/ids.dart';
import '../../data/node/sovereign_identity_material.dart'
    show isRecoveryCertificate;

/// The identity named by a credential after the supplied secret opens it.
/// Null means the secret could not be verified. The opened native signer
/// is never retained by the preview.
typedef CredentialOwnerCheck =
    Future<NodeId?> Function(Uint8List credential, String secret);

Future<NodeId?> nativeCredentialOwner(
  Uint8List credential,
  String secret,
) async {
  try {
    final signer = isRecoveryCertificate(credential)
        ? veil.VeilSovereignSigner.openRecoveryCertificate(credential, secret)
        : veil.VeilSovereignSigner.openBundle(credential, secret);
    try {
      return NodeId(signer.nodeId);
    } finally {
      signer.close();
    }
  } on Object catch (e) {
    // Do not disclose the native error or secret to the diagnostic log.
    devLog(() => 'xVeil[restore]: credential could not open (${e.runtimeType})');
    return null;
  }
}
