import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart' show MissingPluginException;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';
import 'package:xveil/data/storage/managed_fs_platform.dart' show ManagedFsPlatform;
import 'package:xveil/data/storage/storage_acl_approval.dart';
import 'package:xveil/core/posix_file_facts.dart';
import 'package:xveil/data/storage/app_profile.dart';
import 'package:xveil/data/storage/async_kv_log_store.dart';
import 'package:xveil/data/storage/profile_prefs_store.dart';
import 'package:xveil/state/identity_scoped_prefs.dart';

Map<String, Object?> _fileEntries(String path) {
  final raw = File(path);
  if (!raw.existsSync()) return {};
  final json = jsonDecode(raw.readAsStringSync()) as Map<String, dynamic>;
  return (json['e'] as Map<String, dynamic>).map(
    (k, v) => MapEntry(k, (v as Map<String, dynamic>)['v']),
  );
}

void main() {
  late Directory support;
  late SharedPreferencesStorePlatform original;

  setUp(() async {
    support = await Directory.systemTemp.createTemp('xveil-prefs');
    original = SharedPreferencesStorePlatform.instance;
  });

  tearDown(() async {
    SharedPreferencesStorePlatform.instance = original;
    if (support.existsSync()) support.deleteSync(recursive: true);
  });

  final canRefuseDirectoryOpen =
      (Platform.isMacOS || Platform.isLinux) &&
      posixFactsAvailable &&
      posixEuid() != 0;
  for (final (existingCopy, managed) in [
    (false, false),
    (true, false),
    (true, true),
  ]) {
    test(
      'named profile migration retains legacy settings when its namespace '
      'cannot be flushed (existing copy=$existingCopy, managed=$managed)',
      () async {
        const key = 'flutter.locale.decoy';
        final legacy = InMemorySharedPreferencesStore.withData({key: 'ru'});
        final path = profilePrefsPath(support.path, 'decoy');
        if (existingCopy) {
          final existing = await ProfilePreferencesStore.load(path);
          expect(
            await existing.setValue('String', 'flutter.locale', 'ru'),
            isTrue,
          );
        }
        Future<String> install() async {
          final profile = await installProfilePreferences(
            supportDir: support.path,
            args: const ['--profile', 'decoy'],
            environment: const {},
            legacyBackend: legacy,
            openOwnedFile: managed ? ManagedProfilePreferencesFile.open : null,
          );
          if (managed) {
            final installed =
                SharedPreferencesStorePlatform.instance
                    as ProfilePreferencesStore;
            await installed.releaseFile();
          }
          return profile;
        }

        expect(posixChmod(support.path, 0xc0), 0);
        try {
          expect(await install(), 'decoy');
          expect(await legacy.getAll(), {key: 'ru'});
          expect(File(path).existsSync(), existingCopy);
        } finally {
          expect(posixChmod(support.path, 0x1c0), 0);
        }
        expect(await install(), 'decoy');
        expect(await legacy.getAll(), isEmpty);
        expect(_fileEntries(path), {'flutter.locale': 'ru'});
      },
      skip: !canRefuseDirectoryOpen,
    );
  }

  test(
    'native preference startup reports a refused new profile namespace',
    () async {
      final path = profilePrefsPath(support.path, 'decoy');
      expect(posixChmod(support.path, 0xc0), 0);
      ManagedProfilePreferencesFile? owner;
      try {
        await expectLater(
          ManagedProfilePreferencesFile.open(
            path,
          ).then((value) => owner = value),
          throwsA(
            isA<ManagedWorkerFailure>()
                .having(
                  (error) => error.filesystemFailure?.path,
                  'path',
                  support.path,
                )
                .having(
                  (error) => error.filesystemFailure?.posixError,
                  'errno',
                  13,
                ),
          ),
        );
        expect(Directory('${support.path}/profiles').existsSync(), isFalse);
      } finally {
        await owner?.close();
        expect(posixChmod(support.path, 0x1c0), 0);
      }
      final retried = await ManagedProfilePreferencesFile.open(path);
      addTearDown(retried.close);
      expect(await retried.write('{"v":1,"e":{}}'), isTrue);
      expect(await retried.read(), '{"v":1,"e":{}}');
    },
    skip: !canRefuseDirectoryOpen,
  );

  for (final sync in [false, true]) {
    test(
      'a refused preference directory flush preserves the old file (sync=$sync)',
      () async {
        final file = File('${support.path}/settings.json');
        expect(await writePrivateFileAtomically(file, 'original'), isTrue);
        expect(posixChmod(support.path, 0xc0), 0); // 0300
        Object? failure;
        try {
          expect(
            sync
                ? writePrivateFileAtomicallySync(file, 'replacement')
                : await writePrivateFileAtomically(
                    file,
                    'replacement',
                    onFailure: (error) => failure = error,
                  ),
            isFalse,
          );
          if (!sync) {
            expect(
              failure,
              isA<FileSystemException>()
                  .having((error) => error.path, 'path', support.path)
                  .having((error) => error.osError?.errorCode, 'errno', 13),
            );
          }
          expect(file.readAsStringSync(), 'original');
        } finally {
          expect(posixChmod(support.path, 0x1c0), 0);
        }
        expect(await writePrivateFileAtomically(file, 'replacement'), isTrue);
        expect(file.readAsStringSync(), 'replacement');
      },
      skip: !canRefuseDirectoryOpen,
    );
  }

  test(
    'the native preference owner reports the directory that refused the save',
    () async {
      final path = profilePrefsPath(support.path, AppProfiles.defaultName);
      final owner = await ManagedProfilePreferencesFile.open(path);
      addTearDown(owner.close);
      const original = '{"v":1,"e":{}}';
      const replacement =
          '{"v":1,"e":{"flutter.locale":{"t":"String","v":"ru"}}}';
      expect(await owner.write(original), isTrue);
      final parent = File(path).parent.path;
      expect(posixChmod(parent, 0xc0), 0);
      final denial = throwsA(
        isA<ManagedWorkerFailure>()
            .having(
              (failure) => failure.preferencesWriteReason,
              'save failure',
              ManagedPreferencesFailureReason.filesystemAccessDenied,
            )
            .having(
              (failure) => failure.filesystemFailure?.path,
              'directory',
              parent,
            )
            .having(
              (failure) => failure.filesystemFailure?.posixError,
              'errno',
              13,
            ),
      );
      try {
        await expectLater(owner.compareAndConfirm(original), denial);
        await expectLater(owner.compareAndWrite(original, replacement), denial);
        expect(File(path).readAsStringSync(), original);
      } finally {
        expect(posixChmod(parent, 0x1c0), 0);
      }
      final before = posixLstat(path)!;
      expect(await owner.compareAndConfirm(replacement), isNull);
      expect(await owner.compareAndConfirm(original), isTrue);
      expect(posixLstat(path)?.sameObjectAs(before), isTrue);
      expect(await owner.compareAndWrite(original, replacement), isTrue);
      expect(File(path).readAsStringSync(), replacement);
    },
    skip: !canRefuseDirectoryOpen,
  );

  test(
    'legacy cleanup waits for confirmation of an existing preferences copy',
    () async {
      const key = 'flutter.locale';
      final path = profilePrefsPath(support.path, AppProfiles.defaultName);
      final existing = await ProfilePreferencesStore.load(path);
      expect(await existing.setValue('String', key, 'ru'), isTrue);
      final legacy = InMemorySharedPreferencesStore.withData({key: 'ru'});
      Future<String> install() => installProfilePreferences(
        supportDir: support.path,
        args: const [],
        environment: const {},
        legacyBackend: legacy,
      );
      final parent = File(path).parent.path;
      expect(posixChmod(parent, 0xc0), 0);
      try {
        expect(await install(), AppProfiles.defaultName);
        expect(await legacy.getAll(), {key: 'ru'});
      } finally {
        expect(posixChmod(parent, 0x1c0), 0);
      }
      expect(await install(), AppProfiles.defaultName);
      expect(await legacy.getAll(), isEmpty);
      expect(_fileEntries(path), {key: 'ru'});
    },
    skip: !canRefuseDirectoryOpen,
  );

  test(
    'legacy cleanup waits for confirmation of an existing profile choice',
    () async {
      const key = 'flutter.${AppProfiles.activePref}';
      expect(await writeRememberedProfile(support.path, 'decoy'), isTrue);
      final path = profilePrefsPath(support.path, 'decoy');
      final existing = await ProfilePreferencesStore.load(path);
      expect(await existing.setValue('String', 'flutter.locale', 'ru'), isTrue);
      final legacy = InMemorySharedPreferencesStore.withData({key: 'decoy'});
      Future<String> install() => installProfilePreferences(
        supportDir: support.path,
        args: const [],
        environment: const {},
        legacyBackend: legacy,
      );
      expect(posixChmod(support.path, 0xc0), 0);
      try {
        expect(await install(), 'decoy');
        expect(await legacy.getAll(), {key: 'decoy'});
      } finally {
        expect(posixChmod(support.path, 0x1c0), 0);
      }
      expect(await install(), 'decoy');
      expect(await legacy.getAll(), isEmpty);
      expect(await readRememberedProfile(support.path), 'decoy');
    },
    skip: !canRefuseDirectoryOpen,
  );

  test(
    'CAS settings save reports OS denial from the read before writing',
    () async {
      final path = profilePrefsPath(support.path, AppProfiles.defaultName);
      final owner = await ManagedProfilePreferencesFile.open(path);
      expect(await owner.write('{"v":1,"e":{}}'), isTrue);
      final store = await ProfilePreferencesStore.load(path, ownedFile: owner);
      addTearDown(store.releaseFile);
      final warning = ProfilePreferencesStore.writeFailures.first;
      expect(posixChmod(path, 0), 0);
      try {
        await expectLater(
          store.setValue('String', 'flutter.locale', 'ru'),
          throwsA(isA<ManagedWorkerFailure>()),
        );
        final failure = await warning.timeout(const Duration(seconds: 3));
        expect(
          failure.preferencesReadReason,
          ManagedPreferencesFailureReason.filesystemAccessDenied,
        );
        expect(failure.filesystemFailure?.path, endsWith('/xveil.prefs.json'));
      } finally {
        expect(posixChmod(path, 0x180), 0);
      }
    },
    skip: !Platform.isMacOS && !Platform.isLinux || posixEuid() == 0,
  );

  group('the preference file', () {
    test(
      'an unknown format does not install an empty startup backend',
      () async {
        final path = profilePrefsPath(support.path, AppProfiles.defaultName);
        const future = '{"v":2,"e":{}}';
        File(path).writeAsStringSync(future);

        await expectLater(
          installProfilePreferencesOrFallback(
            supportDir: () async => support.path,
            args: const [],
            environment: const {},
          ),
          throwsA(isA<ProfilePreferencesFormatFailure>()),
        );
        expect(SharedPreferencesStorePlatform.instance, same(original));
        expect(File(path).readAsStringSync(), future);
      },
    );

    test(
      'migration keeps unsupported values in the original backend',
      () async {
        final input = <String, Object>{
          'flutter.locale': 'es',
          'flutter.apps': ['app', 2],
        };
        final source = InMemorySharedPreferencesStore.withData(input);
        expect(
          await installProfilePreferences(
            supportDir: support.path,
            args: const [],
            environment: const {},
            legacyBackend: source,
          ),
          AppProfiles.defaultName,
        );
        final path = profilePrefsPath(support.path, AppProfiles.defaultName);
        final reopened = await ProfilePreferencesStore.load(path);
        expect(await reopened.getAll(), {'flutter.locale': 'es'});
        expect(await source.getAll(), input);
      },
    );

    test('round-trips every value type the app stores', () async {
      final path = profilePrefsPath(support.path, AppProfiles.defaultName);
      final store = await ProfilePreferencesStore.load(path);
      await store.setValue('String', 'flutter.locale', 'ru');
      await store.setValue('Bool', 'flutter.onboarded', true);
      await store.setValue('Int', 'flutter.chat_page', 40);
      await store.setValue('Double', 'flutter.scale', 2.0);
      await store.setValue('StringList', 'flutter.apps', <String>['a', 'b']);

      final reopened = await ProfilePreferencesStore.load(path);
      final all = await reopened.getAll();
      expect(all['flutter.locale'], 'ru');
      expect(all['flutter.onboarded'], true);
      expect(all['flutter.chat_page'], 40);
      // A double that happens to be integral must not come back an int — the
      // cast in getDouble would throw somewhere far from here.
      expect(all['flutter.scale'], isA<double>());
      expect(all['flutter.apps'], <String>['a', 'b']);
    });

    test('a Double written as a whole number still reads back double', () async {
      // The type tag, not the JSON shape, decides. `2` and `2.0` are the same
      // number to a parser; `getDouble` on an int throws a cast error far from
      // wherever the value was written.
      final path = profilePrefsPath(support.path, AppProfiles.defaultName);
      File(path).writeAsStringSync(
        '{"v":1,"e":{"flutter.scale":{"t":"Double","v":2}}}',
      );
      final store = await ProfilePreferencesStore.load(path);
      expect((await store.getAll())['flutter.scale'], isA<double>());
    });

    test('lives inside the profile directory, one file each', () async {
      final real = await ProfilePreferencesStore.load(
        profilePrefsPath(support.path, AppProfiles.defaultName),
      );
      await real.setValue('String', 'flutter.vpn_routing_policy', 'REAL');

      final decoy = await ProfilePreferencesStore.load(
        profilePrefsPath(support.path, 'decoy'),
      );
      expect(
        (await decoy.getAll())['flutter.vpn_routing_policy'],
        isNull,
        reason: 'the decoy must not inherit the real profile posture',
      );

      await decoy.setValue('String', 'flutter.vpn_routing_policy', 'DECOY');
      expect(
        File('${support.path}/profiles/decoy/xveil.prefs.json').existsSync(),
        isTrue,
      );
      // ...and writing on one side does not reach the other.
      expect((await real.getAll())['flutter.vpn_routing_policy'], 'REAL');
      expect(
        _fileEntries(
          '${support.path}/xveil.prefs.json',
        )['flutter.vpn_routing_policy'],
        'REAL',
      );
    });

    test('key names carry no profile name', () async {
      final decoy = await ProfilePreferencesStore.load(
        profilePrefsPath(support.path, 'decoy'),
      );
      await decoy.setValue('String', 'flutter.proxy_routing', 'direct');

      final keys = _fileEntries(
        '${support.path}/profiles/decoy/xveil.prefs.json',
      ).keys;
      expect(keys, contains('flutter.proxy_routing'));
      expect(
        keys.where((k) => k.contains('decoy')),
        isEmpty,
        reason: 'a key list that names profiles IS a roster of them',
      );
    });

    test('a posture value one profile writes is invisible to the other', () async {
      // End to end through the real key helper: what a controller actually
      // calls, against the store `installProfilePreferences` installs.
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData(const {});
      expect(
        await installProfilePreferences(
          supportDir: support.path,
          args: const ['--profile', 'decoy'],
        ),
        'decoy',
      );
      await SharedPreferencesStorePlatform.instance.setValue(
        'String',
        'flutter.${identityScopedPrefKey('vpn_routing_policy')}',
        'DECOY-ONLY',
      );

      final keys = _fileEntries(
        '${support.path}/profiles/decoy/xveil.prefs.json',
      ).keys;
      expect(keys, contains('flutter.vpn_routing_policy'));
      expect(
        keys.where((k) => k.contains('decoy')),
        isEmpty,
        reason: 'the profile name must not be spelled into the key',
      );

      // Relaunch on the real profile: it must see nothing the decoy wrote.
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData(const {});
      await installProfilePreferences(supportDir: support.path, args: const []);
      final real = await SharedPreferencesStorePlatform.instance.getAll();
      expect(real['flutter.vpn_routing_policy'], isNull);
    });

    test('a truncated file is an empty store, not a failed launch', () async {
      final path = profilePrefsPath(support.path, AppProfiles.defaultName);
      File(path).writeAsStringSync('{"v":1,"e":{"flutter.a":');
      final store = await ProfilePreferencesStore.load(path);
      expect(await store.getAll(), isEmpty);
      await store.setValue('String', 'flutter.a', 'again');
      expect((await store.getAll())['flutter.a'], 'again');
    });
  });

  group('the active profile pointer', () {
    test('overlapping choices are saved in request order', () async {
      expect(await writeRememberedProfile(support.path, 'default'), isTrue);
      final saved = await Future.wait([
        writeRememberedProfile(support.path, 'first'),
        writeRememberedProfile(support.path, 'second'),
        writeRememberedProfile(support.path, 'last'),
      ]);
      expect(saved, [true, true, true]);
      expect(await readRememberedProfile(support.path), 'last');
      expect(
        await installProfilePreferences(
          supportDir: support.path,
          args: const [],
          environment: const {},
          legacyBackend: InMemorySharedPreferencesStore.empty(),
        ),
        'last',
      );
    });

    test('a failed choice leaves the current choice and can be retried', () async {
      expect(await writeRememberedProfile(support.path, 'first'), isTrue);
      final temporary = Directory('${activeProfilePath(support.path)}.tmp')
        ..createSync();
      expect(await writeRememberedProfile(support.path, 'last'), isFalse);
      expect(await readRememberedProfile(support.path), 'first');
      temporary.deleteSync();
      expect(await writeRememberedProfile(support.path, 'last'), isTrue);
      expect(await readRememberedProfile(support.path), 'last');
    });

    test('another process can hold the profile choice lock', () async {
      expect(await writeRememberedProfile(support.path, 'first'), isTrue);
      final fixture = File('${support.path}/hold-choice-lock.dart')
        ..writeAsStringSync(r'''
import 'dart:io';

Future<void> main(List<String> args) async {
  final file = await File(args.single).open(mode: FileMode.append);
  try {
    await file.lock();
    stdout.writeln('held');
    await stdin.drain<void>();
  } finally {
    await file.close();
  }
}
''');
      final child = await Process.start(
        'dart',
        [fixture.path, '${activeProfilePath(support.path)}.lock'],
        environment: {if (Platform.isMacOS) 'TMPDIR': '/private/tmp/'},
        runInShell: Platform.isWindows,
      );
      final output = StreamIterator(
        child.stdout.transform(utf8.decoder).transform(const LineSplitter()),
      );
      final stderr = child.stderr.drain<void>();
      try {
        expect(
          await output.moveNext().timeout(const Duration(seconds: 10)),
          isTrue,
        );
        expect(output.current, 'held');
        expect(await writeRememberedProfile(support.path, 'last'), isFalse);
        expect(await readRememberedProfile(support.path), 'first');
      } finally {
        await child.stdin.close();
        final status = await child.exitCode.timeout(
          const Duration(seconds: 5),
          onTimeout: () {
            child.kill();
            return child.exitCode;
          },
        );
        await output.cancel();
        await stderr;
        expect(status, 0);
      }

      expect(await writeRememberedProfile(support.path, 'last'), isTrue);
      expect(await readRememberedProfile(support.path), 'last');
    });

    test('is a file, and refuses a name this build would not accept', () async {
      expect(await readRememberedProfile(support.path), isNull);
      await writeRememberedProfile(support.path, 'decoy');
      expect(await readRememberedProfile(support.path), 'decoy');
      expect(File('${support.path}/xveil.profile').existsSync(), isTrue);

      File('${support.path}/xveil.profile').writeAsStringSync('../escape');
      expect(await readRememberedProfile(support.path), isNull);
    });
  });

  group('migration off the system store', () {
    test(
      'defers migration until the profile directory can be listed',
      () async {
        final profiles = '${support.path}/profiles';
        final obstruction = File(profiles)..writeAsStringSync('occupied');
        final selectedPath = profilePrefsPath(support.path, 'default');
        final selected = await ProfilePreferencesStore.load(selectedPath);
        expect(
          await selected.setValue('String', 'flutter.locale', 'es'),
          isTrue,
        );
        final before = File(selectedPath).readAsBytesSync();
        const old = {
          'flutter.locale': 'ru',
          'flutter.proxy_routing.decoy': 'decoy-route',
        };
        final legacy = InMemorySharedPreferencesStore.withData(old);

        Future<String> launch() => installProfilePreferences(
          supportDir: support.path,
          args: const [],
          environment: const {},
          legacyBackend: legacy,
        );

        expect(await launch(), AppProfiles.defaultName);
        expect(await legacy.getAll(), old);
        expect(File(selectedPath).readAsBytesSync(), before);
        expect(obstruction.readAsStringSync(), 'occupied');

        obstruction.deleteSync();
        Directory('$profiles/decoy').createSync(recursive: true);
        expect(await launch(), AppProfiles.defaultName);
        expect(await legacy.getAll(), isEmpty);
        expect(_fileEntries(profilePrefsPath(support.path, 'decoy')), {
          'flutter.proxy_routing': 'decoy-route',
        });
        expect(File(selectedPath).readAsBytesSync(), before);
      },
    );

    for (final addDuringClear in [false, true]) {
      test(
        'preserves keys added during migration (during clear: $addDuringClear)',
        () async {
          final legacy = _AddsPreferencesDuringMigration({
            'flutter.locale': 'ru',
          }, addDuringClear: addDuringClear);
          expect(
            await installProfilePreferences(
              supportDir: support.path,
              args: const [],
              environment: const {},
              legacyBackend: legacy,
            ),
            AppProfiles.defaultName,
          );
          expect(await legacy.getAll(), _AddsPreferencesDuringMigration.added);
          final values = _fileEntries(
            profilePrefsPath(support.path, 'default'),
          );
          expect(values, {'flutter.locale': 'ru'});

          // The next launch can pick up the retained choice and the new setting.
          expect(
            await installProfilePreferences(
              supportDir: support.path,
              args: const [],
              environment: const {},
              legacyBackend: legacy,
            ),
            'decoy',
          );
          expect(await readRememberedProfile(support.path), 'decoy');
          expect(_fileEntries(profilePrefsPath(support.path, 'default')), {
            'flutter.locale': 'ru',
            'flutter.theme': 'dark',
          });
          expect(await legacy.getAll(), isEmpty);
        },
      );
    }

    test('moves each value to its profile and EMPTIES the old store', () async {
      // What an existing install looks like: everything in one system store,
      // with the profile glued onto the key.
      Directory('${support.path}/profiles/decoy').createSync(recursive: true);
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData({
            'flutter.profile.active.v1': 'default',
            'flutter.proxy_routing': 'REAL-EXIT',
            'flutter.vpn_routing_policy': '{"apps":["org.real.app"]}',
            'flutter.proxy_routing.decoy': 'DECOY-EXIT',
            'flutter.onboarded.decoy': true,
            'flutter.storage.lean_padding.v1': true,
          });
      final legacy = SharedPreferencesStorePlatform.instance;

      final profile = await installProfilePreferences(
        supportDir: support.path,
        args: const [],
      );
      expect(profile, AppProfiles.defaultName);

      final mine = _fileEntries('${support.path}/xveil.prefs.json');
      expect(mine['flutter.proxy_routing'], 'REAL-EXIT');
      expect(mine['flutter.vpn_routing_policy'], '{"apps":["org.real.app"]}');
      // A version suffix is not a profile suffix: `.v1` must survive intact.
      expect(mine['flutter.storage.lean_padding.v1'], true);
      expect(
        mine.keys.where((k) => k.contains('.decoy')),
        isEmpty,
        reason: 'the decoy keys belong to the decoy, not to this profile',
      );
      expect(mine['flutter.proxy_routing'], isNot('DECOY-EXIT'));

      final theirs = _fileEntries(
        '${support.path}/profiles/decoy/xveil.prefs.json',
      );
      expect(theirs['flutter.proxy_routing'], 'DECOY-EXIT');
      expect(theirs['flutter.onboarded'], true, reason: 'suffix stripped');

      // THE HALF THAT CLOSES THE LEAK. Copying alone leaves a second copy in
      // the store iOS backs up, which is the whole finding.
      expect(
        await legacy.getAll(),
        isEmpty,
        reason: 'the system store must be emptied, not merely read',
      );
    });

    test(
      'preserves a legacy value changed after the migration snapshot',
      () async {
        final source = _ChangesLegacyValueAfterSnapshot(
          {
            'flutter.locale': 'ru',
            'flutter.apps': ['app'],
          },
          key: 'flutter.locale',
          nextValue: 'es',
        );
        Future<String> launch() => installProfilePreferences(
          supportDir: support.path,
          args: const [],
          environment: const {},
          legacyBackend: source,
        );
        await launch();
        expect(await source.getAll(), {'flutter.locale': 'es'});
        expect(await SharedPreferencesStorePlatform.instance.getAll(), {
          'flutter.locale': 'ru',
          'flutter.apps': ['app'],
        });
        await launch();
        expect(await source.getAll(), isEmpty);
        expect(await SharedPreferencesStorePlatform.instance.getAll(), {
          'flutter.locale': 'es',
          'flutter.apps': ['app'],
        });

        final current = SharedPreferencesStorePlatform.instance;
        expect(
          await current.setValue('String', 'flutter.locale', 'fr'),
          isTrue,
        );
        expect(await source.setValue('String', 'flutter.locale', 'de'), isTrue);
        await launch();
        expect(await source.getAll(), isEmpty);
        expect(await SharedPreferencesStorePlatform.instance.getAll(), {
          'flutter.locale': 'fr',
          'flutter.apps': ['app'],
        });
      },
    );

    test('a stale launch cannot replace a newer imported setting', () async {
      const key = 'flutter.locale.decoy';
      Directory('${support.path}/profiles/decoy').createSync(recursive: true);
      final source = _PausesFirstLegacySnapshot({key: 'ru'});
      Future<String> launch() => installProfilePreferences(
        supportDir: support.path,
        args: const [],
        environment: const {},
        legacyBackend: source,
      );
      final staleLaunch = launch();
      await source.captured.future;
      try {
        expect(await source.setValue('String', key, 'es'), isTrue);
        await launch();
        expect(await source.getAll(), isEmpty);
      } finally {
        source.resume.complete();
        await staleLaunch;
      }
      expect(_fileEntries(profilePrefsPath(support.path, 'decoy')), {
        'flutter.locale': 'es',
      });
      expect(_fileEntries(profilePrefsPath(support.path, 'default')), isEmpty);
    });

    test('refreshes a legacy copy in a sibling profile', () async {
      const key = 'flutter.locale.decoy';
      Directory('${support.path}/profiles/decoy').createSync(recursive: true);
      final source = _ChangesLegacyValueAfterSnapshot(
        {key: 'ru'},
        key: key,
        nextValue: 'es',
      );
      Future<String> launch() => installProfilePreferences(
        supportDir: support.path,
        args: const [],
        environment: const {},
        legacyBackend: source,
      );
      expect(await launch(), AppProfiles.defaultName);
      expect(await source.getAll(), {key: 'es'});
      expect(await launch(), AppProfiles.defaultName);
      expect(await source.getAll(), isEmpty);
      expect(_fileEntries(profilePrefsPath(support.path, 'decoy')), {
        'flutter.locale': 'es',
      });
      expect(await SharedPreferencesStorePlatform.instance.getAll(), isEmpty);
    });

    test('does not publish a legacy profile choice that has changed', () async {
      const key = 'flutter.${AppProfiles.activePref}';
      final source = _ChangesLegacyValueAfterSnapshot(
        {key: 'private', 'flutter.locale.private': 'ru'},
        key: key,
        nextValue: 'decoy',
      );
      Future<String> launch() => installProfilePreferences(
        supportDir: support.path,
        args: const [],
        environment: const {},
        legacyBackend: source,
      );
      expect(await launch(), 'private');
      expect(await readRememberedProfile(support.path), isNull);
      expect((await source.getAll())[key], 'decoy');

      expect(await launch(), 'decoy');
      expect(await readRememberedProfile(support.path), 'decoy');
      expect(await source.getAll(), isEmpty);
    });

    test('the remembered profile decides which file is installed', () async {
      await writeRememberedProfile(support.path, 'decoy');
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData({
            'flutter.proxy_routing.decoy': 'DECOY-EXIT',
            'flutter.proxy_routing': 'REAL-EXIT',
          });

      final profile = await installProfilePreferences(
        supportDir: support.path,
        args: const [],
      );
      expect(profile, 'decoy');

      final installed = await SharedPreferencesStorePlatform.instance.getAll();
      expect(installed['flutter.proxy_routing'], 'DECOY-EXIT');
      expect(
        installed['flutter.proxy_routing'],
        isNot('REAL-EXIT'),
        reason: 'the decoy must not read the real profile through the store',
      );
    });

    test('an explicit --profile still wins and is not remembered', () async {
      await writeRememberedProfile(support.path, 'decoy');
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData(const {});

      final profile = await installProfilePreferences(
        supportDir: support.path,
        args: const ['--profile', 'lab'],
      );
      expect(profile, 'lab');
      expect(
        await readRememberedProfile(support.path),
        'decoy',
        reason: 'a one-shot flag must not rewrite what the user chose',
      );
    });

    test('a value already in the file is not overwritten by the old one', () async {
      final path = profilePrefsPath(support.path, AppProfiles.defaultName);
      final existing = await ProfilePreferencesStore.load(path);
      await existing.setValue('String', 'flutter.proxy_routing', 'NEW');
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData({
            'flutter.proxy_routing': 'STALE',
          });

      await installProfilePreferences(supportDir: support.path, args: const []);

      final installed = await SharedPreferencesStorePlatform.instance.getAll();
      expect(installed['flutter.proxy_routing'], 'NEW');
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  // Audit X-01. The pointer the migration threw away.
  // ─────────────────────────────────────────────────────────────────────────
  group('the profile an upgrade inherits', () {
    test('is still the same one on the SECOND launch, not just the first', () async {
      // The install being reproduced: the choice is where it has always been —
      // the system store — and the file pointer does not exist yet.
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData({
            'flutter.${AppProfiles.activePref}': 'private',
            'flutter.proxy_routing.private': 'PRIVATE-EXIT',
          });
      final systemStore = SharedPreferencesStorePlatform.instance;

      // FIRST launch after the upgrade. This one was never in doubt: the
      // pointer is still readable, so the right profile is picked.
      expect(
        await installProfilePreferences(
          supportDir: support.path,
          args: const [],
          environment: const {},
        ),
        'private',
      );
      expect(
        await systemStore.getAll(),
        isEmpty,
        reason: 'the system store must still be emptied — that is the leak',
      );

      // SECOND launch. A new process, and the system store the first launch
      // emptied. THIS is the finding: with the pointer left uncarried there is
      // nothing on disk to read, and the app comes up on `default` — a
      // different identity, a different posture, and an onboarding screen.
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData(const {});
      expect(
        await installProfilePreferences(
          supportDir: support.path,
          args: const [],
          environment: const {},
        ),
        'private',
        reason: 'the second launch must land where the first one did',
      );

      // And the settings went with it rather than to the default profile.
      final installed = await SharedPreferencesStorePlatform.instance.getAll();
      expect(installed['flutter.proxy_routing'], 'PRIVATE-EXIT');
    });

    test('is recorded in the file pointer, once, before anything is erased', () async {
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData({
            'flutter.${AppProfiles.activePref}': 'private',
          });
      await installProfilePreferences(
        supportDir: support.path,
        args: const [],
        environment: const {},
      );
      expect(await readRememberedProfile(support.path), 'private');
    });

    test('a --profile flag runs elsewhere WITHOUT taking the choice with it', () async {
      // Both halves in one launch: the flag decides this run, and the pointer
      // that the clear is about to destroy is still carried across untouched.
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData({
            'flutter.${AppProfiles.activePref}': 'private',
          });

      expect(
        await installProfilePreferences(
          supportDir: support.path,
          args: const ['--profile', 'lab'],
          environment: const {},
        ),
        'lab',
      );
      expect(
        await readRememberedProfile(support.path),
        'private',
        reason: 'a one-shot flag must never become the remembered choice',
      );

      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData(const {});
      expect(
        await installProfilePreferences(
          supportDir: support.path,
          args: const [],
          environment: const {},
        ),
        'private',
        reason: 'the next flag-less launch goes back to what the user chose',
      );
    });

    test('XVEIL_PROFILE is one-shot too and rewrites no pointer', () async {
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData({
            'flutter.${AppProfiles.activePref}': 'private',
          });

      expect(
        await installProfilePreferences(
          supportDir: support.path,
          args: const [],
          environment: const {AppProfiles.envVar: 'lab'},
        ),
        'lab',
      );
      expect(
        await readRememberedProfile(support.path),
        'private',
        reason: 'an environment variable is an instruction, not a choice',
      );
    });

    test('an existing file pointer is never overwritten by the old one', () async {
      await writeRememberedProfile(support.path, 'decoy');
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData({
            'flutter.${AppProfiles.activePref}': 'private',
          });

      expect(
        await installProfilePreferences(
          supportDir: support.path,
          args: const [],
          environment: const {},
        ),
        'decoy',
      );
      expect(
        await readRememberedProfile(support.path),
        'decoy',
        reason: 'the file pointer is the newer record of the two',
      );
    });

    test('says WHICH source decided, so the caller can tell them apart', () {
      expect(
        AppProfiles.resolveWithSource(
          args: const ['--profile', 'lab'],
          environment: const {AppProfiles.envVar: 'env'},
          pointer: 'ptr',
          legacyPointer: 'old',
        ).source,
        ProfileSource.argument,
      );
      expect(
        AppProfiles.resolveWithSource(
          environment: const {AppProfiles.envVar: 'env'},
          pointer: 'ptr',
          legacyPointer: 'old',
        ).source,
        ProfileSource.environment,
      );
      expect(
        AppProfiles.resolveWithSource(
          environment: const {},
          pointer: 'ptr',
          legacyPointer: 'old',
        ).source,
        ProfileSource.newPointer,
      );
      final legacy = AppProfiles.resolveWithSource(
        environment: const {},
        legacyPointer: 'old',
      );
      expect(legacy.source, ProfileSource.legacyPointer);
      expect(legacy.name, 'old');
      expect(
        AppProfiles.resolveWithSource(environment: const {}).source,
        ProfileSource.fallbackDefault,
      );
      // An unusable legacy pointer is not a source at all, so nothing is
      // carried and the store may be emptied.
      expect(
        AppProfiles.resolveWithSource(
          environment: const {},
          legacyPointer: '../escape',
        ).source,
        ProfileSource.fallbackDefault,
      );
    });
  });

  test(
    'unreadable legacy preferences are not treated as an empty store',
    () async {
      final path = profilePrefsPath(support.path, AppProfiles.defaultName);
      final file = File(path)
        ..createSync(recursive: true)
        ..writeAsStringSync('{"v":1,"e":{}}');
      if (posixEuid() == 0) return;
      expect(posixChmod(path, 0), 0);
      addTearDown(() => posixChmod(file.path, 0x180));
      await expectLater(
        ProfilePreferencesStore.load(path),
        throwsA(isA<FileSystemException>()),
      );
    },
    skip: !(Platform.isMacOS || Platform.isLinux),
  );

  // ─────────────────────────────────────────────────────────────────────────
  // Audit X-02. A write that says it worked when it did not.
  // ─────────────────────────────────────────────────────────────────────────
  group('a write that did not land', () {
    // A rename onto a DIRECTORY cannot succeed, which is the same shape of
    // refusal a full disk or a read-only mount produces — and unlike either of
    // those it can be arranged on demand.
    void blockWritesTo(String path) =>
        Directory(path).createSync(recursive: true);

    test('is reported to the caller, not swallowed', () async {
      final path = profilePrefsPath(support.path, AppProfiles.defaultName);
      final store = await ProfilePreferencesStore.load(path);
      blockWritesTo(path);

      expect(
        await store.setValue('String', 'flutter.proxy_routing', 'EXIT'),
        isFalse,
        reason: 'every mutator used to return true no matter what happened',
      );
      expect(await store.remove('flutter.proxy_routing'), isFalse);
      expect(await store.clear(), isFalse);
    });

    test('leaves the system store ALONE instead of erasing the only copy', () async {
      // The decoy's destination cannot be written, so its settings exist
      // nowhere else yet. Emptying the source here is data loss, and the
      // settings lost are the ones that decide how a container is opened.
      blockWritesTo('${support.path}/profiles/decoy/xveil.prefs.json');
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData({
            'flutter.proxy_routing': 'REAL-EXIT',
            'flutter.proxy_routing.decoy': 'DECOY-EXIT',
          });
      final systemStore = SharedPreferencesStorePlatform.instance;

      await installProfilePreferences(
        supportDir: support.path,
        args: const [],
        environment: const {},
      );

      expect(
        (await systemStore.getAll())['flutter.proxy_routing.decoy'],
        'DECOY-EXIT',
        reason: 'the only remaining copy must survive a failed migration',
      );
    });

    test('of the carried pointer also stops the system store being emptied', () async {
      // X-01 and X-02 meeting: if the pointer cannot be recorded, clearing the
      // store would forget which profile this install runs on.
      blockWritesTo('${activeProfilePath(support.path)}.tmp');
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData({
            'flutter.${AppProfiles.activePref}': 'private',
            'flutter.proxy_routing.private': 'PRIVATE-EXIT',
          });
      final systemStore = SharedPreferencesStorePlatform.instance;

      expect(
        await installProfilePreferences(
          supportDir: support.path,
          args: const [],
          environment: const {},
        ),
        'private',
      );
      expect(
        (await systemStore.getAll())['flutter.${AppProfiles.activePref}'],
        'private',
        reason:
            'without the pointer anywhere on disk, the old store is the only '
            'thing that still knows the answer',
      );
    });

    test('a system store that refuses to clear keeps the copies it made', () async {
      SharedPreferencesStorePlatform.instance = _RefusesToClear({
        'flutter.proxy_routing': 'REAL-EXIT',
      });

      await installProfilePreferences(
        supportDir: support.path,
        args: const [],
        environment: const {},
      );

      // The old code awaited `clear()` and logged success whatever it returned.
      // Nothing can force a store to comply, but the migration must not lose
      // the values over it either.
      expect(
        _fileEntries('${support.path}/xveil.prefs.json')['flutter.proxy_routing'],
        'REAL-EXIT',
      );
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  // Audit X-04. The suffix that matched first instead of longest.
  // ─────────────────────────────────────────────────────────────────────────
  group('routing a suffixed key to its profile', () {
    test('takes the LONGEST profile name, not the first one that fits', () {
      const known = {'default', 'a', 'x.a'};
      expect(
        routeLegacyKey('proxy_routing.x.a', known),
        (owner: 'x.a', key: 'proxy_routing'),
      );
      expect(
        routeLegacyKey('proxy_routing.a', known),
        (owner: 'a', key: 'proxy_routing'),
      );
      // Still not a profile just because it ends in a dot-something.
      expect(
        routeLegacyKey('storage.lean_padding.v1', known),
        (owner: 'default', key: 'storage.lean_padding.v1'),
      );
    });

    test('does not hand `x.a` settings to profile `a`', () async {
      Directory('${support.path}/profiles/a').createSync(recursive: true);
      Directory('${support.path}/profiles/x.a').createSync(recursive: true);
      SharedPreferencesStorePlatform.instance =
          InMemorySharedPreferencesStore.withData({
            'flutter.proxy_routing.x.a': 'X-A-EXIT',
            'flutter.proxy_routing.a': 'A-EXIT',
          });

      await installProfilePreferences(
        supportDir: support.path,
        args: const [],
        environment: const {},
      );

      final xa = _fileEntries('${support.path}/profiles/x.a/xveil.prefs.json');
      final a = _fileEntries('${support.path}/profiles/a/xveil.prefs.json');
      expect(xa['flutter.proxy_routing'], 'X-A-EXIT');
      expect(a['flutter.proxy_routing'], 'A-EXIT');
      expect(
        a.keys,
        isNot(contains('flutter.proxy_routing.x')),
        reason: 'matching `.a` first invents that key and files it under `a`',
      );
      expect(
        a.values,
        isNot(contains('X-A-EXIT')),
        reason: 'one profile routing policy must not arrive in another',
      );
    });

    test('reads a directory name the way the host writes paths', () {
      // What `Directory.listSync` hands back on Windows. Splitting on `/`
      // returned the whole string, so no profile was ever recognised there and
      // every suffixed value migrated into the default profile.
      expect(
        lastPathSegment(
          r'C:\Users\me\AppData\Roaming\xveil\profiles\decoy',
          windows: true,
        ),
        'decoy',
      );
      // Windows accepts both separators.
      expect(lastPathSegment(r'C:\xveil/profiles/decoy', windows: true), 'decoy');
      expect(
        lastPathSegment('/home/me/.local/share/xveil/profiles/decoy'),
        'decoy',
      );
      // ...and on POSIX a backslash is an ordinary character in a name, so
      // splitting on it there would invent a segment.
      expect(lastPathSegment(r'/tmp/xveil/a\b', windows: false), r'a\b');
    });
  });

  // ─────────────────────────────────────────────────────────────────────────
  // Audit X-05. Who else on this machine can read the posture.
  // ─────────────────────────────────────────────────────────────────────────
  group('the files on disk', () {
    final skipReason = Platform.isWindows || !posixFactsAvailable
        ? 'POSIX modes are not the access boundary on this host'
        : null;

    test('are owner-only, and so is the directory holding them', () async {
      final path = profilePrefsPath(support.path, 'decoy');
      final store = await ProfilePreferencesStore.load(path);
      expect(
        await store.setValue('String', 'flutter.vpn_routing_policy', 'POSTURE'),
        isTrue,
      );

      expect(posixLstat(path)?.permissions, 0x180, reason: '0600');
      expect(
        posixLstat('${support.path}/profiles/decoy')?.permissions,
        0x1C0,
        reason: '0700',
      );
      expect(
        posixLstat(path)?.groupOrOtherWritable,
        isFalse,
        reason: 'another local user must not be able to rewrite the posture',
      );
    }, skip: skipReason);

    test('include the active-profile pointer, which names the identity', () async {
      expect(await writeRememberedProfile(support.path, 'decoy'), isTrue);
      expect(
        posixLstat(activeProfilePath(support.path))?.permissions,
        0x180,
        reason: 'which profile is in use is the fact most worth hiding',
      );
    }, skip: skipReason);

    test('keep permissions on an existing support directory', () async {
      expect(posixChmod(support.path, 0x1ed), 0);
      expect(await writeRememberedProfile(support.path, 'decoy'), isTrue);
      expect(posixLstat(support.path)?.permissions, 0x1ed);
      expect(posixLstat(activeProfilePath(support.path))?.permissions, 0x180);
    }, skip: skipReason);

    test('keep read permissions on the existing profile choice', () async {
      expect(await writeRememberedProfile(support.path, 'decoy'), isTrue);
      final path = activeProfilePath(support.path);
      expect(posixChmod(path, 0x1a0), 0); // 0640
      final previous = storageAclApprovalsForWorker();
      addTearDown(() => restoreStorageAclApprovals(previous));
      approveStorageAcl(const ManagedFsPlatform().inspectAcl(path).aclWarning!.fingerprint);
      expect(await writeRememberedProfile(support.path, 'default'), isTrue);
      expect(posixLstat(path)?.permissions, 0x1a0);
      expect(await readRememberedProfile(support.path), 'default');
    }, skip: skipReason);

    test('clear the inherited Darwin read ACL before writing the payload', () async {
      final acl = Process.runSync('/bin/chmod', [
        '+a', 'everyone allow read,file_inherit,only_inherit', support.path,
      ]);
      expect(acl.exitCode, 0, reason: acl.stderr.toString());
      final file = File(activeProfilePath(support.path));
      expect(await writePrivateFileAtomically(file, 'decoy'), isTrue);
      expect(const ManagedFsPlatform().inspect(file.path).ownerOnly, isTrue);
      expect(file.readAsStringSync(), 'decoy');
      expect(File('${file.path}.tmp').existsSync(), isFalse);
    }, skip: !Platform.isMacOS);

    test('are renamed into place, leaving no temporary behind', () async {
      expect(await writeRememberedProfile(support.path, 'decoy'), isTrue);
      expect(
        File('${activeProfilePath(support.path)}.tmp').existsSync(),
        isFalse,
      );
      expect(await readRememberedProfile(support.path), 'decoy');
    });

    test('are never written THROUGH a symlink planted at the temporary', () async {
      final victim = File('${support.path}/somebody-elses-file')
        ..writeAsStringSync('untouched');
      Link(
        '${activeProfilePath(support.path)}.tmp',
      ).createSync(victim.path);

      expect(await writeRememberedProfile(support.path, 'decoy'), isTrue);
      expect(
        victim.readAsStringSync(),
        'untouched',
        reason: 'the write must land in our own file, not down the link',
      );
      expect(await readRememberedProfile(support.path), 'decoy');
    }, skip: skipReason);
  });

  /// FAIL-CLOSED, and the assertion is about WHICH store is active — not about
  /// whether an error was reported.
  ///
  /// The install ends, on its last line, with the assignment that swaps the
  /// backend. Everything before it is file work that a platform can refuse. In
  /// `main` that was wrapped in "never fatal" and nothing else, so a refusal
  /// left `SharedPreferencesStorePlatform.instance` at the plugin default —
  /// i.e. the system store, i.e. iCloud, encrypted backups, and profile names
  /// glued into key names. One failed mkdir undid audit XV-16 in full.
  group('when the install cannot be done', () {
    /// The system store as the plugin leaves it: a sentinel that must NEVER be
    /// what a failed install settles on.
    final systemStore = _SystemStoreStandIn();

    setUp(() => SharedPreferencesStorePlatform.instance = systemStore);

    test('the active store is NOT the system one', () async {
      final errors = <Object>[];
      final profile = await installProfilePreferencesOrFallback(
        // Exactly how this fails in the field: path_provider has no answer on
        // this platform, so the directory lookup throws before any of the
        // install runs.
        supportDir: () async => throw MissingPluginException('no path_provider'),
        args: const [],
        onError: (e, _) => errors.add(e),
      );

      final active = SharedPreferencesStorePlatform.instance;
      expect(
        identical(active, systemStore),
        isFalse,
        reason:
            'a failed install must not leave the process writing its posture '
            'into the platform store — that is the leak XV-16 closed',
      );
      expect(active, isA<InMemorySharedPreferencesStore>());
      expect(await active.getAll(), isEmpty);
      expect(profile, AppProfiles.defaultName);
      expect(errors, hasLength(1), reason: 'the failure is still reported');
    });

    test('what is written afterwards does not reach the system store', () async {
      await installProfilePreferencesOrFallback(
        supportDir: () async => throw MissingPluginException('no path_provider'),
        args: const [],
      );
      await SharedPreferencesStorePlatform.instance.setValue(
        'String',
        'flutter.vpn_routing_policy',
        '{"apps":["org.example.app"]}',
      );
      expect(
        await systemStore.getAll(),
        isEmpty,
        reason: 'the routing policy is posture, and it must not go to backup',
      );
    });

    test('a SUCCESSFUL install still gets the real file store', () async {
      final profile = await installProfilePreferencesOrFallback(
        supportDir: () async => support.path,
        args: const [],
      );
      expect(profile, AppProfiles.defaultName);
      expect(
        SharedPreferencesStorePlatform.instance,
        isA<ProfilePreferencesStore>(),
        reason: 'the fallback must not be what every launch ends up on',
      );
    });

    test('the fallback never displaces a file store already installed', () async {
      await installProfilePreferencesOrFallback(
        supportDir: () async => support.path,
        args: const [],
      );
      final installed = SharedPreferencesStorePlatform.instance;
      installEphemeralPreferences();
      expect(identical(SharedPreferencesStorePlatform.instance, installed), isTrue);
    });
  });
}

/// Stands in for whatever the plugin registered — `NSUserDefaults` on iOS. The
/// point of the group above is that this object is not what a failed install
/// leaves behind.
class _SystemStoreStandIn extends InMemorySharedPreferencesStore {
  _SystemStoreStandIn() : super.empty();
}

class _ChangesLegacyValueAfterSnapshot extends InMemorySharedPreferencesStore {
  _ChangesLegacyValueAfterSnapshot(
    super.data, {
    required this.key,
    required this.nextValue,
  }) : super.withData();

  final String key;
  final String nextValue;

  bool _changed = false;

  @override
  Future<Map<String, Object>> getAll() async {
    final captured = await super.getAll();
    if (!_changed) {
      _changed = true;
      await setValue('String', key, nextValue);
    }
    return captured;
  }
}

class _PausesFirstLegacySnapshot extends InMemorySharedPreferencesStore {
  _PausesFirstLegacySnapshot(super.data) : super.withData();

  final captured = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<Map<String, Object>> getAll() async {
    final snapshot = await super.getAll();
    if (!captured.isCompleted) {
      captured.complete();
      await resume.future;
    }
    return snapshot;
  }
}

class _AddsPreferencesDuringMigration extends InMemorySharedPreferencesStore {
  _AddsPreferencesDuringMigration(super.data, {required this.addDuringClear})
    : super.withData();

  final bool addDuringClear;

  static const added = {
    'flutter.theme': 'dark',
    'flutter.${AppProfiles.activePref}': 'decoy',
  };
  bool _added = false;

  Future<void> _add() async {
    if (_added) return;
    _added = true;
    for (final entry in added.entries) {
      await setValue('String', entry.key, entry.value);
    }
  }

  @override
  Future<Map<String, Object>> getAll() async {
    final snapshot = await super.getAll();
    if (!addDuringClear) await _add();
    return snapshot;
  }

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async {
    if (addDuringClear) await _add();
    return super.clearWithParameters(parameters);
  }
}

/// A system store that accepts everything and clears nothing — the case the old
/// migration reported as a success because it never looked at the answer.
class _RefusesToClear extends InMemorySharedPreferencesStore {
  _RefusesToClear(super.data) : super.withData();

  @override
  Future<bool> clear() async => false;

  @override
  Future<bool> clearWithParameters(ClearParameters parameters) async => false;
}
