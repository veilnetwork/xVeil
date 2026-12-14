// The local API section on the privacy screen: folded away while it is off,
// open with its status and controls while it is on.
//
// A screen about privacy should not spend a permanent row on a developer
// affordance that is switched off — but it must never hide a LISTENING socket
// and the credentials that reach it behind a collapse. So the fold is
// conditional on the state, and these tests pin both directions plus the two
// ways an async toggle can go wrong: a second tap during the first one's await,
// and a screen that is gone before the change finishes.
//
// The change is held open with a gated `putSetting`, not by hoping a pump lands
// inside the await: against the in-memory fake the whole enable completes in
// microtasks, so an ungated "during" assertion measures the fake, not the code.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/features/settings/privacy_settings_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/api_server.dart';
import 'package:xveil/state/providers.dart';

import 'support/fake_hv_container.dart';

const _advanced = Key('privacy-api-advanced');
const _apiSwitch = Key('privacy-api-switch');

/// Holds the API's own enable/disable write until the test lets it through.
class _GatedStorage extends HiddenVolumeStorage {
  _GatedStorage() : super(FakeHvContainer().passwordOpener);

  Completer<void>? gate;
  int enabledWrites = 0;

  @override
  Future<void> putSetting(String key, String value) async {
    if (key == 'api.enabled') {
      enabledWrites++;
      final held = gate;
      if (held != null) await held.future;
    }
    await super.putSetting(key, value);
  }
}

Widget _app(HiddenVolumeStorage storage, Widget home) => ProviderScope(
  overrides: [storageProvider.overrideWithValue(storage)],
  child: MaterialApp(
    localizationsDelegates: AppL10n.localizationsDelegates,
    supportedLocales: AppL10n.supportedLocales,
    home: home,
  ),
);

Future<({AppL10n l, _GatedStorage storage})> _pumpScreen(
  WidgetTester tester,
) async {
  ApiServerController.debugBindPort = 0;
  addTearDown(() => ApiServerController.debugBindPort = kApiPort);

  final storage = _GatedStorage();
  await storage.open(password: 'pw', createIfMissing: true);
  await tester.pumpWidget(_app(storage, const PrivacySettingsScreen()));
  await tester.pumpAndSettle();
  return (
    l: AppL10n.of(tester.element(find.byType(PrivacySettingsScreen))),
    storage: storage,
  );
}

/// Tiles are the tap targets, never their labels: a Text inside a scrolled
/// ListTile can resolve to a point the hit test misses, and `tap` only warns.
Future<void> _tapTile(WidgetTester tester, Finder tile) async {
  await tester.scrollUntilVisible(tile, 200);
  await tester.ensureVisible(tile);
  await tester.pumpAndSettle();
  await tester.tap(tile);
  await tester.pumpAndSettle();
}

/// Holds the next enable/disable write open, and always releases it: a test
/// that fails mid-flight must not leave a pending write for the next one.
Completer<void> _hold(_GatedStorage storage) {
  final gate = Completer<void>();
  storage.gate = gate;
  addTearDown(() {
    if (!gate.isCompleted) gate.complete();
  });
  return gate;
}

Future<void> _revealSwitch(WidgetTester tester) async {
  await _tapTile(tester, find.byKey(_advanced));
  final tile = find.byKey(_apiSwitch);
  await tester.scrollUntilVisible(tile, 200);
  await tester.ensureVisible(tile);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('off, the API waits inside a collapsed Advanced tile', (
    tester,
  ) async {
    final (:l, storage: _) = await _pumpScreen(tester);

    final advanced = find.byKey(_advanced);
    await tester.scrollUntilVisible(advanced, 200);
    await tester.pumpAndSettle();

    expect(find.text(l.settingsAdvanced), findsOneWidget);
    expect(
      find.byKey(_apiSwitch),
      findsNothing,
      reason: 'a collapsed tile must not leave the API switch in the tree',
    );
    expect(find.text(l.settingsApiAddToken), findsNothing);
    expect(find.textContaining('127.0.0.1:'), findsNothing);

    await _tapTile(tester, advanced);
    expect(
      find.byKey(_apiSwitch),
      findsOneWidget,
      reason: 'opening Advanced is how the API is reached at all',
    );
    expect(
      tester.widget<SwitchListTile>(find.byKey(_apiSwitch)).value,
      isFalse,
    );
  });

  testWidgets('on, the section stands open with its status and controls', (
    tester,
  ) async {
    final (:l, storage: _) = await _pumpScreen(tester);
    await _tapTile(tester, find.byKey(_advanced));
    await _tapTile(tester, find.byKey(_apiSwitch));

    expect(
      find.byKey(_advanced),
      findsNothing,
      reason: 'a live socket is state, and state does not live in a collapse',
    );
    expect(tester.widget<SwitchListTile>(find.byKey(_apiSwitch)).value, isTrue);
    expect(
      find.textContaining('127.0.0.1:'),
      findsOneWidget,
      reason: 'the endpoint it is listening on is the active status',
    );
    expect(find.text(l.settingsApiAddToken), findsOneWidget);
    // enable() mints one full token so the API is usable the moment it is on.
    expect(find.text('default'), findsOneWidget);
    expect(find.byTooltip(l.settingsApiRevoke), findsOneWidget);
  });

  testWidgets('off again, the controls fold back into Advanced', (
    tester,
  ) async {
    final (:l, storage: _) = await _pumpScreen(tester);
    await _tapTile(tester, find.byKey(_advanced));
    await _tapTile(tester, find.byKey(_apiSwitch));
    await _tapTile(tester, find.byKey(_apiSwitch));

    expect(find.byKey(_advanced), findsOneWidget);
    expect(find.byKey(_apiSwitch), findsNothing);
    expect(find.text(l.settingsApiAddToken), findsNothing);
    expect(find.textContaining('127.0.0.1:'), findsNothing);

    // Re-opening shows the switch off, not a stale "on" from the last build.
    await _tapTile(tester, find.byKey(_advanced));
    expect(
      tester.widget<SwitchListTile>(find.byKey(_apiSwitch)).value,
      isFalse,
    );
  });

  testWidgets('a second tap during the change does not run a second change', (
    tester,
  ) async {
    final (:l, :storage) = await _pumpScreen(tester);
    await _revealSwitch(tester);
    final gate = _hold(storage);

    await tester.tap(find.byKey(_apiSwitch));
    await tester.pump();
    expect(storage.enabledWrites, 1);
    expect(
      tester.widget<SwitchListTile>(find.byKey(_apiSwitch)).onChanged,
      isNull,
      reason: 'the switch must refuse a second change while one is running',
    );

    // A second tap lands on a disabled tile and must not queue another write.
    await tester.tap(find.byKey(_apiSwitch), warnIfMissed: false);
    await tester.pump();
    expect(storage.enabledWrites, 1);

    gate.complete();
    await tester.pumpAndSettle();
    expect(storage.enabledWrites, 1);
    expect(tester.widget<SwitchListTile>(find.byKey(_apiSwitch)).value, isTrue);
    // One enable, so one minted default token — not two.
    expect(find.text('default'), findsOneWidget);
    expect(find.byTooltip(l.settingsApiRevoke), findsOneWidget);
  });

  testWidgets('a change that finishes after the screen is gone is harmless', (
    tester,
  ) async {
    final storage = (await _pumpScreen(tester)).storage;
    await _revealSwitch(tester);
    final gate = _hold(storage);

    await tester.tap(find.byKey(_apiSwitch));
    await tester.pump();

    // Only the screen goes: the container stays up, so this measures the
    // switch's own completion and not the teardown of everything else.
    await tester.pumpWidget(_app(storage, const SizedBox.shrink()));
    await tester.pump();
    expect(find.byKey(_apiSwitch), findsNothing);

    gate.complete();
    await tester.pumpAndSettle();
    expect(
      tester.takeException(),
      isNull,
      reason: 'the completion must not setState on a disposed State',
    );
    expect(storage.enabledWrites, 1);
  });
}
