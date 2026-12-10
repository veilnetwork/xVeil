import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:xveil/core/boot_session_clock.dart';
import 'package:xveil/state/nickname_peers.dart';
import 'package:xveil/state/providers.dart';

import 'support/fake_setting_storage.dart';

void main() {
  test('legacy future check date cannot suppress revalidation', () {
    const binding = PeerNickname(
      name: 'alicename',
      checkedAtUnix: 1783659000,
      ownerChanged: true,
    );
    expect(binding.needsRecheck(1783658999, null), isTrue);
    expect(binding.needsRecheck(1783659001, null), isFalse);
    expect(binding.needsRecheck(1783659000 + 21600, null), isTrue);
  });

  test(
    'a different boot or changed legacy stamp does not inherit elapsed evidence',
    () {
      const wall = 1783659000;
      final marker = 'c' * 64;
      final initial = PeerNickname.checked(
        name: 'alicename',
        checkedAtUnix: wall,
        ownerChanged: false,
        boot: BootSessionClock(marker, () => const Duration(hours: 10)),
      );
      final json = initial.toJson();
      final same = BootSessionClock(marker, () => const Duration(hours: 20));
      final other = BootSessionClock('d' * 64, () => const Duration(hours: 20));
      expect(initial.needsRecheck(wall + 60, same), isTrue);
      expect(initial.needsRecheck(wall + 60, other), isFalse);
      expect(initial.needsRecheck(wall - 60, other), isTrue);
      json['at'] = wall + 120;
      final legacy = PeerNickname.fromJson(json)!;
      expect(legacy.checkBootMarker, isNull);
      expect(legacy.needsRecheck(wall + 120, same), isFalse);
    },
  );

  test(
    'ordinary nickname revalidation observes elapsed time and keeps the pinned peer',
    () async {
      final pinned = 'a' * 64;
      final other = 'b' * 64;
      final marker = 'c' * 64;
      final storage = FakeSettingStorage();
      const base = 1783659000;
      var wall = base;
      var uptime = const Duration(hours: 100);
      final initial = PeerNickname.checked(
        name: 'alicename',
        checkedAtUnix: wall,
        ownerChanged: false,
        boot: BootSessionClock(marker, () => uptime),
      );
      await storage.putSetting('nickname.peer:$pinned', jsonEncode(initial));
      var queries = 0;
      String? owner = other;
      ProviderContainer open() => ProviderContainer(
        overrides: [
          storageProvider.overrideWithValue(storage),
          peerNicknameBootClockProvider.overrideWith(
            (ref) async => BootSessionClock(marker, () => uptime),
          ),
          peerNicknameWallClockProvider.overrideWithValue(() => wall),
          peerNicknameResolverProvider.overrideWithValue((name) async {
            expect(name, initial.name);
            queries++;
            return owner;
          }),
        ],
      );
      final first = open();
      wall = base + const Duration(days: 3650).inSeconds;
      uptime += const Duration(hours: 1);
      expect(
        (await first.read(peerNicknameProvider(pinned).future))?.ownerChanged,
        isFalse,
      );
      expect(queries, 0);
      first.dispose();

      // A new process on the same boot restores the persisted cadence.
      final second = open();
      addTearDown(second.dispose);
      wall = base - const Duration(days: 3650).inSeconds;
      uptime += const Duration(hours: 4, minutes: 59);
      expect(
        (await second.read(peerNicknameProvider(pinned).future))?.ownerChanged,
        isFalse,
      );
      expect(queries, 0);
      uptime += const Duration(minutes: 1);
      second.invalidate(peerNicknameProvider(pinned));
      final changed = await second.read(peerNicknameProvider(pinned).future);
      expect(changed?.ownerChanged, isTrue);
      expect(queries, 1);
      expect(await storage.getSetting('nickname.peer:$other'), isNull);
      final persisted = PeerNickname.fromJson(
        jsonDecode((await storage.getSetting('nickname.peer:$pinned'))!),
      );
      expect(persisted?.checkedAtUnix, wall);
      expect(persisted?.checkBootMarker, marker);
      expect(persisted?.ownerChanged, isTrue);
      second.invalidate(peerNicknameProvider(pinned));
      await second.read(peerNicknameProvider(pinned).future);
      expect(queries, 1);

      // An unavailable lookup does not remove an existing warning.
      owner = null;
      uptime += const Duration(hours: 6);
      second.invalidate(peerNicknameProvider(pinned));
      expect(
        (await second.read(peerNicknameProvider(pinned).future))?.ownerChanged,
        isTrue,
      );
      expect(queries, 2);
    },
  );

  test('PeerNickname json round-trip', () {
    const binding = PeerNickname(
      name: 'alicename',
      checkedAtUnix: 1783659000,
      ownerChanged: false,
    );
    final back = PeerNickname.fromJson(
      jsonDecode(jsonEncode(binding)) as Object,
    );
    expect(back, isNotNull);
    expect(back!.name, 'alicename');
    expect(back.checkedAtUnix, 1783659000);
    expect(back.ownerChanged, false);
  });

  test('PeerNickname ownerChanged flag survives round-trip', () {
    const binding = PeerNickname(
      name: 'takenname',
      checkedAtUnix: 1,
      ownerChanged: true,
    );
    final back = PeerNickname.fromJson(
      jsonDecode(jsonEncode(binding)) as Object,
    );
    expect(back!.ownerChanged, true);
  });

  test('PeerNickname.fromJson rejects junk', () {
    expect(PeerNickname.fromJson('nope'), isNull);
    expect(PeerNickname.fromJson(<String, dynamic>{}), isNull);
    expect(PeerNickname.fromJson(<String, dynamic>{'name': 7}), isNull);
    expect(PeerNickname.fromJson(null), isNull);
  });
}
