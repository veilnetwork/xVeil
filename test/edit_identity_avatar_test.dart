import 'package:flutter/foundation.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/domain/profile_avatar.dart';
import 'package:xveil/features/identity/profile_avatar.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/profile_avatar.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/self_presentation.dart';

import 'support/fake_hv_container.dart';

void main() {
  testWidgets(
    'profile ID fits, copies in full and deletion follows the photo',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.binding.setSurfaceSize(const Size(320, 680));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = FakeHvContainer().storage();
      await store.open(password: 'fixture', createIfMissing: true);
      final changes = StreamController<ProfileAvatar?>.broadcast();
      final id = 'a1' * 32;
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copied = call.arguments['text'] as String;
          }
          return null;
        },
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storageProvider.overrideWithValue(store),
            selfPresentationProvider.overrideWithValue((
              label: '@long_test_nickname',
              nickname: 'long_test_nickname',
              nodeId: id,
            )),
            profileAvatarProvider('').overrideWith((_) => changes.stream),
          ],
          child: const MaterialApp(
            locale: Locale('ru'),
            localizationsDelegates: AppL10n.localizationsDelegates,
            supportedLocales: AppL10n.supportedLocales,
            home: Scaffold(
              body: SingleChildScrollView(child: EditIdentityAvatar()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final l = AppL10n.of(tester.element(find.byType(EditIdentityAvatar)));
      expect(find.text(l.avatarRemove), findsNothing);
      final mobile =
          defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS;
      expect(find.text(id), mobile ? findsNothing : findsOneWidget);
      expect(
        find.text('a1a1a1a1…a1a1a1'),
        mobile ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.byKey(const ValueKey('copy-profile-id')));
      await tester.pumpAndSettle();
      expect(copied, id);
      expect(find.text(l.avatarSharingHint), findsNothing);
      await tester.tap(find.byIcon(Icons.help_outline));
      await tester.pumpAndSettle();
      expect(find.text(l.avatarSharingHint), findsOneWidget);
      Navigator.of(tester.element(find.byType(AlertDialog))).pop();
      await tester.pumpAndSettle();
      changes.add(
        ProfileAvatar(1, image.encodeJpg(image.Image(width: 16, height: 16))),
      );
      await tester.pumpAndSettle();
      expect(find.text(l.avatarRemove), findsOneWidget);
      changes.add(const ProfileAvatar(2, null));
      await tester.pumpAndSettle();
      expect(find.text(l.avatarRemove), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await changes.close();
      await store.close();
    },
    variant: TargetPlatformVariant(<TargetPlatform>{
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.macOS,
      TargetPlatform.windows,
      TargetPlatform.linux,
    }),
  );
}
