import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'providers.dart' show prefsProvider;

bool get supportsCapturePreference =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.macOS;

// iOS also installs a native shield before the app switcher takes its snapshot.
bool get supportsFocusPreference => defaultTargetPlatform != TargetPlatform.iOS;

const showUnfocusedKey = 'privacy.show_unfocused.v1';
final showUnfocusedProvider =
    AsyncNotifierProvider<ProtectedScreenCapturePreference, bool>(
      () => ProtectedScreenCapturePreference(
        key: showUnfocusedKey,
        defaultAllowed: false,
      ),
    );

const protectedScreenCaptureKey = 'privacy.protected_screen_capture.v1';

final protectedScreenCaptureProvider =
    AsyncNotifierProvider<ProtectedScreenCapturePreference, bool>(
      ProtectedScreenCapturePreference.new,
    );

class ProtectedScreenCapturePreference extends AsyncNotifier<bool> {
  ProtectedScreenCapturePreference({
    this.key = protectedScreenCaptureKey,
    this.defaultAllowed = true,
  });

  final String key;
  final bool defaultAllowed;

  @override
  Future<bool> build() async {
    final prefs = await ref.watch(prefsProvider.future);
    // Only unset preferences use the default. Keep explicit
    // choices across upgrades and fail closed for malformed values.
    final value = prefs.get(key);
    return value == null ? defaultAllowed : value == true;
  }

  Future<bool> set(bool allowed) async {
    final previous = state.asData;
    final preferences = ref.read(prefsProvider);
    final prefs = preferences.asData?.value;
    if (state.isLoading ||
        preferences.isLoading ||
        previous == null ||
        prefs == null) {
      return false;
    }
    state = const AsyncLoading();
    var saved = false;
    try {
      saved = await prefs.setBool(key, allowed);
      return saved;
    } catch (_) {
      return false;
    } finally {
      if (ref.mounted) {
        final current = ref.read(prefsProvider);
        if (!current.isLoading && identical(prefs, current.asData?.value)) {
          state = saved ? AsyncData(allowed) : previous;
        }
      }
    }
  }
}
