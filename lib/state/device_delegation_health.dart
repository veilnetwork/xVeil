import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/node/device_delegation_health.dart';
import 'app_controller.dart' show sessionWorkIdentityProvider;
import 'providers.dart';

/// Read only the admitted identity's live stack. Time itself can expire a
/// delegation, so refresh while there is an authenticated observer, even
/// when zero peer events arrive. No network requests or private data leave
/// the stack.
final deviceDelegationHealthProvider =
    Provider.autoDispose<DeviceDelegationHealth>((ref) {
      if (ref.watch(sessionWorkIdentityProvider) == null) {
        return noDeviceDelegation;
      }
      final stack = ref.watch(realStackProvider);
      if (stack == null) {
        if (ref.watch(nodeBootStateProvider)?.identityMaterialUnavailable ==
            true) {
          return (
            state: DeviceDelegationState.unavailable,
            validUntilUnix: null,
          );
        }
        return noDeviceDelegation;
      }
      if (stack.identityDir == null) return noDeviceDelegation;
      final timer = Timer(const Duration(seconds: 30), ref.invalidateSelf);
      ref.onDispose(timer.cancel);
      return stack.ownDeviceDelegationHealth();
    });
