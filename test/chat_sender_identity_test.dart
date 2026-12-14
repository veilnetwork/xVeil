import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/storage/storage.dart';
import 'package:xveil/features/chat/chat_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/multi_identity_session.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/screen_lock_controller.dart';

class _Store extends Fake implements Storage {
  @override
  bool get isOpen => true;
}

class _Session extends Fake implements MultiIdentitySession {
  _Session(this.spaces);
  final Map<String, Storage> spaces;
  @override
  List<String> get labels => spaces.keys.toList();
  @override
  Storage? storageFor(String label) => spaces[label];
}

class _Lock extends ScreenLockController {
  @override
  ScreenLockState build() => const ScreenLockState();
  void cover() => state = state.copyWith(locked: true);
}

void main() {
  testWidgets(
    'sender is limited to the matching open space and hidden on lock',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final owner = 'Example ' * 14;
      final store = _Store();
      final spaces = {owner: store};
      final lock = _Lock();
      final c = ProviderContainer(
        overrides: [
          sessionProvider.overrideWith((_) => _Session(spaces)),
          activeIdentityProvider.overrideWith((_) => owner),
          screenLockProvider.overrideWith(() => lock),
        ],
      );
      addTearDown(c.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: c,
          child: MaterialApp(
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: Scaffold(body: ChatSenderIdentity(storage: store)),
          ),
        ),
      );
      final badge = find.textContaining(owner);
      expect(badge, findsNothing);
      c.read(sessionProvider.notifier).state = _Session({
        ...spaces,
        'other': _Store(),
      });
      await tester.pump();
      expect(badge, findsOneWidget);
      expect(tester.takeException(), isNull);
      c.read(activeIdentityProvider.notifier).state = 'other';
      await tester.pump();
      expect(badge, findsNothing);
      c.read(activeIdentityProvider.notifier).state = owner;
      await tester.pump();
      expect(badge, findsOneWidget);
      lock.cover();
      await tester.pump();
      expect(badge, findsNothing);
    },
  );
}
