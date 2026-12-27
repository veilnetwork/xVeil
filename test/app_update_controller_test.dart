import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/core/boot_session_clock.dart';
import 'package:xveil/data/update/install_prefs.dart';

import 'support/expect_before.dart';
import 'package:xveil/data/update/app_update.dart';
import 'package:xveil/state/app_update_controller.dart';

/// The check has to be quiet in two directions at once: it must not nag, and
/// it must not turn a launch into an error. Everything below is one of those.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const page = 'https://github.com/veilnetwork/xVeil/releases/tag/v9.9.9';
  const body =
      '{"tag_name":"v9.9.9","html_url":"$page",'
      '"draft":false,"prerelease":false}';

  AppUpdateChecker answering(String text, {List<Uri>? asked}) =>
      AppUpdateChecker(
        running: '0.13.3+11',
        fetcher: (uri) async {
          asked?.add(uri);
          return text;
        },
      );

  late Directory support;
  late InstallUpdatePrefs installPrefs;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    support = Directory.systemTemp.createTempSync('xveil-install');
    installPrefs = InstallUpdatePrefs(InstallUpdatePrefs.pathIn(support.path));
  });
  tearDown(() => support.deleteSync(recursive: true));

  /// A container reading the install-wide pair from this test's own file.
  ProviderContainer withInstallPrefs() => ProviderContainer(
    overrides: [
      installUpdatePrefsProvider.overrideWith((ref) async => installPrefs),
    ],
  );

  test('a stored opt-out is honoured on the very first launch', () async {
    // The setting exists to stop an outbound connection to github.com that
    // says this device runs xVeil. It is loaded asynchronously, and the
    // automatic check runs when the app becomes usable — which can be first.
    // Reading the provider optimistically answered "on" for somebody who had
    // turned it off, and the request went out before their choice arrived.
    installPrefs.enabled = false;
    final container = withInstallPrefs();
    addTearDown(container.dispose);
    final asked = <Uri>[];

    // Deliberately WITHOUT reading updateCheckEnabledProvider first: that read
    // is what would have given the stored value time to arrive, and a launch
    // does not necessarily do it.
    await container
        .read(appUpdateProvider.notifier)
        .checkIfDue(checker: answering(body, asked: asked));

    expect(asked, isEmpty, reason: 'asked github.com after an opt-out');
    expect(container.read(appUpdateProvider), isNull);
  });

  test('and a stored opt-IN still asks', () async {
    // Vacuity guard: a check that never asks satisfies the test above.
    installPrefs.enabled = true;
    final container = withInstallPrefs();
    addTearDown(container.dispose);
    final asked = <Uri>[];

    await container
        .read(appUpdateProvider.notifier)
        .checkIfDue(checker: answering(body, asked: asked));

    expect(asked, hasLength(1));
  });

  test('a choice made in this session wins over the stored one', () async {
    // The switch was just moved. The stored value may still be being written,
    // and it must not be the one that decides.
    installPrefs.enabled = true;
    final container = withInstallPrefs();
    addTearDown(container.dispose);
    final asked = <Uri>[];

    await container.read(updateCheckEnabledProvider.notifier).set(false);
    await container
        .read(appUpdateProvider.notifier)
        .checkIfDue(checker: answering(body, asked: asked));

    expect(asked, isEmpty);
  });

  test('a fresh install waits for consent and then checks daily', () async {
    expect(
      installPrefs.enabled,
      isNull,
      reason: 'a missing file is a fresh install',
    );
    final container = withInstallPrefs();
    addTearDown(container.dispose);
    final asked = <Uri>[];
    final controller = container.read(appUpdateProvider.notifier);
    final now = DateTime.utc(2026, 8, 26, 12);

    await controller.checkIfDue(
      now: now,
      checker: answering(body, asked: asked),
    );
    expect(asked, isEmpty);
    installPrefs.enabled = true;
    await controller.checkIfDue(
      now: now,
      checker: answering(body, asked: asked),
    );

    expect(asked, hasLength(1));
    expect(container.read(appUpdateProvider)?.tag, 'v9.9.9');
    expect(installPrefs.lastCheck, isNotNull);
    final firstCheck = installPrefs.lastCheck;
    await controller.checkIfDue(
      now: now.add(const Duration(hours: 3)),
      checker: answering(body, asked: asked),
    );

    expect(asked, hasLength(1), reason: 'once a day, not once a launch');
    expect(
      installPrefs.lastCheck,
      firstCheck,
      reason: 'skipping a check does not defer the next one',
    );
    await controller.checkIfDue(
      now: now.add(const Duration(hours: 25)),
      checker: answering(body, asked: asked),
    );

    expect(asked, hasLength(2), reason: 'a day later it checks again');
  });

  test(
    'daily automatic check follows elapsed time across same-boot restart',
    () async {
      final base = DateTime.utc(2026, 12, 9);
      var uptime = const Duration(hours: 3);
      var elapsed = Duration.zero;
      final path = installPrefs.path;
      InstallUpdatePrefs open() => InstallUpdatePrefs(
        path,
        bootClock: BootSessionClock('same-boot', () => uptime),
        elapsed: () => elapsed,
      );
      installPrefs = open();
      installPrefs.enabled = true;
      final asked = <Uri>[];
      final first = withInstallPrefs();
      await first
          .read(appUpdateProvider.notifier)
          .checkIfDue(
            now: base,
            checker: answering(body, asked: asked),
          );
      uptime += const Duration(hours: 2);
      elapsed += const Duration(hours: 2);
      await first
          .read(appUpdateProvider.notifier)
          .checkIfDue(
            now: base.add(const Duration(days: 3650)),
            checker: answering(body, asked: asked),
          );
      expect(asked, hasLength(1));
      first.dispose();

      // New process, same OS boot, calendar ten years behind. A carried legacy
      // preference with a later display date must not replace the witness.
      elapsed = Duration.zero;
      SharedPreferences.setMockInitialValues({
        kUpdateLastCheckPrefKey: base
            .add(const Duration(days: 1))
            .millisecondsSinceEpoch,
      });
      installPrefs = open();
      final second = withInstallPrefs();
      addTearDown(second.dispose);
      final behind = base.subtract(const Duration(days: 3650));
      final controller = second.read(appUpdateProvider.notifier);
      await controller.checkIfDue(
        now: behind,
        checker: answering(body, asked: asked),
      );
      expect(asked, hasLength(1));
      expect(
        installPrefs.lastCheck?.millisecondsSinceEpoch,
        base.millisecondsSinceEpoch,
      );
      uptime += const Duration(hours: 21, minutes: 59);
      elapsed += const Duration(hours: 21, minutes: 59);
      await controller.checkIfDue(
        now: behind,
        checker: answering(body, asked: asked),
      );
      expect(asked, hasLength(1));
      uptime += const Duration(minutes: 1);
      elapsed += const Duration(minutes: 1);
      await controller.checkIfDue(
        now: behind,
        checker: answering(body, asked: asked),
      );
      expect(asked, hasLength(2));
      expect(installPrefs.lastCheck, behind);
    },
  );

  test('a different boot does not interpret a previous uptime', () {
    final base = DateTime.utc(2026, 12, 9);
    final path = installPrefs.path;
    InstallUpdatePrefs(
      path,
      bootClock: BootSessionClock('old', () => const Duration(hours: 1)),
    ).recordCheck(base);
    final reopened = InstallUpdatePrefs(
      path,
      bootClock: BootSessionClock('new', () => const Duration(hours: 100)),
    );
    expect(reopened.elapsedCheckAge, isNull);
    expect(reopened.checkDue(base.add(const Duration(hours: 1))), isFalse);
    expect(reopened.checkDue(base.add(const Duration(days: 1))), isTrue);
  });

  test('a later legacy build stamp cannot inherit a stale uptime witness', () {
    final base = DateTime.utc(2026, 12, 9);
    final path = installPrefs.path;
    InstallUpdatePrefs(
      path,
      bootClock: BootSessionClock('same', () => const Duration(hours: 1)),
    ).recordCheck(base);
    // Older builds preserve unknown install keys when writing a new date.
    final file = File(path);
    final raw = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    final later = base.add(const Duration(hours: 24));
    raw['lastCheckMs'] = later.millisecondsSinceEpoch;
    file.writeAsStringSync(jsonEncode(raw));
    final reopened = InstallUpdatePrefs(
      path,
      bootClock: BootSessionClock('same', () => const Duration(hours: 25)),
    );
    expect(reopened.elapsedCheckAge, isNull);
    expect(reopened.checkDue(later), isFalse);
  });

  test('session elapsed interval survives an unavailable boot witness', () {
    final base = DateTime.utc(2026, 12, 9);
    var elapsed = Duration.zero;
    final prefs = InstallUpdatePrefs(installPrefs.path, elapsed: () => elapsed);
    prefs.recordCheck(base);
    elapsed = const Duration(hours: 23);
    expect(prefs.checkDue(base.add(const Duration(days: 3650))), isFalse);
    elapsed = const Duration(hours: 24);
    expect(prefs.checkDue(base.subtract(const Duration(days: 3650))), isTrue);
  });

  test('a check that FAILS still counts as asked today', () async {
    installPrefs.enabled = true;
    // Otherwise a device that cannot reach github.com asks on every launch —
    // exactly the traffic pattern the interval exists to prevent.
    final container = withInstallPrefs();
    addTearDown(container.dispose);
    final controller = container.read(appUpdateProvider.notifier);
    final now = DateTime.utc(2026, 8, 26, 12);

    await controller.checkIfDue(
      now: now,
      checker: AppUpdateChecker(
        running: '0.13.3+11',
        fetcher: (_) async => throw Exception('offline'),
      ),
    );
    expect(container.read(appUpdateProvider), isNull);

    final asked = <Uri>[];
    await controller.checkIfDue(
      now: now.add(const Duration(hours: 2)),
      checker: answering(body, asked: asked),
    );
    expect(asked, isEmpty);
  });

  test('with the switch off it never asks', () async {
    final container = withInstallPrefs();
    addTearDown(container.dispose);
    await container.read(updateCheckEnabledProvider.notifier).set(false);

    final asked = <Uri>[];
    await container
        .read(appUpdateProvider.notifier)
        .checkIfDue(checker: answering(body, asked: asked));

    expect(asked, isEmpty);
    expect(container.read(appUpdateProvider), isNull);
  });

  test('the switch survives a rebuild', () async {
    final first = withInstallPrefs();
    await first.read(updateCheckEnabledProvider.notifier).set(false);
    first.dispose();

    final second = withInstallPrefs();
    addTearDown(second.dispose);
    // The notifier loads asynchronously; read once to build it, then settle.
    second.read(updateCheckEnabledProvider);
    await Future<void>.delayed(Duration.zero);

    expect(second.read(updateCheckEnabledProvider), isFalse);
  });

  test('pressing check now ignores the interval', () async {
    installPrefs.enabled = true;
    final container = withInstallPrefs();
    addTearDown(container.dispose);
    final controller = container.read(appUpdateProvider.notifier);

    await controller.checkIfDue(checker: answering(body));
    final asked = <Uri>[];
    final found = await controller.checkNow(
      checker: answering(body, asked: asked),
    );

    expect(asked, hasLength(1), reason: 'the person is looking at the screen');
    expect(found?.tag, 'v9.9.9');
  });

  test(
    'dismissing puts the offer away without forgetting the release',
    () async {
      installPrefs.enabled = true;
      final container = withInstallPrefs();
      addTearDown(container.dispose);
      final controller = container.read(appUpdateProvider.notifier);

      await controller.checkIfDue(checker: answering(body));
      expect(container.read(appUpdateProvider), isNotNull);

      controller.dismiss();
      // The name of this test was already the intended behaviour; the
      // assertion under it recorded the defect. `dismiss` cleared the state,
      // and the settings tile watches that state — so Settings answered "Up
      // to date" about a release it knew about (report4 UI-2).
      expect(
        container.read(appUpdateProvider),
        isNotNull,
        reason: 'the release was forgotten, not put away',
      );
      expect(controller.bannerDismissedFor('v9.9.9'), isTrue);

      // Pressing check-now finds it again: dismissing is not "never tell me".
      expect(
        (await controller.checkNow(checker: answering(body)))?.tag,
        'v9.9.9',
      );
    },
  );

  test('nothing newer means nothing to show', () async {
    // Premise for the tests above: they pass because v9.9.9 IS newer, not
    // because the controller shows whatever it is handed.
    final container = withInstallPrefs();
    addTearDown(container.dispose);

    await container
        .read(appUpdateProvider.notifier)
        .checkIfDue(
          checker: AppUpdateChecker(
            running: '0.13.3+11',
            fetcher: (_) async => '{"tag_name":"v0.13.3","html_url":"$page"}',
          ),
        );

    expect(container.read(appUpdateProvider), isNull);
  });

  group('the choice belongs to the install, not to a profile', () {
    // `SharedPreferences` looks install-wide and is not: production swaps the
    // platform backend for a file inside the ACTIVE PROFILE's directory. So a
    // person who turned checks off in one profile got a request to github.com
    // from the next one, and the daily throttle restarted per profile — one
    // beacon each, timed to that profile being opened.
    //
    // Modelled the way it happens: the same install file, two containers, as
    // two profiles would be.
    test('an opt-out made in one profile holds in another', () async {
      final a = withInstallPrefs();
      await a.read(updateCheckEnabledProvider.notifier).set(false);
      a.dispose();

      final b = withInstallPrefs();
      addTearDown(b.dispose);
      final asked = <Uri>[];
      await b
          .read(appUpdateProvider.notifier)
          .checkIfDue(checker: answering(body, asked: asked));

      expect(
        asked,
        isEmpty,
        reason: 'the second profile asked github.com anyway',
      );
    });

    test(
      'and the daily throttle is not restarted by switching profile',
      () async {
        installPrefs.enabled = true;
        final now = DateTime(2026, 8, 26, 9);
        final a = withInstallPrefs();
        final askedA = <Uri>[];
        await a
            .read(appUpdateProvider.notifier)
            .checkIfDue(
              now: now,
              checker: answering(body, asked: askedA),
            );
        expect(askedA, hasLength(1));
        a.dispose();

        final b = withInstallPrefs();
        addTearDown(b.dispose);
        final askedB = <Uri>[];
        await b
            .read(appUpdateProvider.notifier)
            .checkIfDue(
              now: now.add(const Duration(hours: 1)),
              checker: answering(body, asked: askedB),
            );

        expect(
          askedB,
          isEmpty,
          reason: 'each profile got its own beacon, one per day each',
        );
      },
    );

    test('the stamp names no profile', () {
      // What is shared has to be worth sharing: a stamp that said WHICH
      // profile checked would make a hidden one announce itself, which is the
      // opposite of the point.
      installPrefs.lastCheck = DateTime(2026, 8, 26);
      installPrefs.enabled = false;

      final raw = File(
        InstallUpdatePrefs.pathIn(support.path),
      ).readAsStringSync();

      expect(raw, contains('lastCheckMs'));
      expect(raw, contains('enabled'));
      expect(raw, isNot(contains('profile')));
    });
  });

  group('a choice made before this store existed', () {
    // The pair moved from `SharedPreferences` to a file beside the profile
    // directories. What the move left behind was the choice: nothing read the
    // old key, so an upgrade found an empty store, took the default, and asked
    // github.com on behalf of somebody who had turned checks off
    // (report16 XV-13).
    test(
      'an opt-out from the old store is honoured after the upgrade',
      () async {
        SharedPreferences.setMockInitialValues({
          kUpdateCheckEnabledPrefKey: false,
        });
        final container = withInstallPrefs();
        addTearDown(container.dispose);
        final asked = <Uri>[];

        await container
            .read(appUpdateProvider.notifier)
            .checkIfDue(checker: answering(body, asked: asked));

        expect(
          asked,
          isEmpty,
          reason: 'the upgrade asked github.com despite a stored opt-out',
        );
        expect(
          installPrefs.enabled,
          isFalse,
          reason: 'it was not carried over',
        );
      },
    );

    test(
      'an opt-IN from the old store is NOT carried across profiles',
      () async {
        // The old keys are per profile, so a `true` in one says nothing about
        // another — while an opt-out anywhere is a choice to respect
        // everywhere. Only the direction that sends no packet travels.
        SharedPreferences.setMockInitialValues({
          kUpdateCheckEnabledPrefKey: true,
        });
        final container = withInstallPrefs();
        addTearDown(container.dispose);

        await container.read(updateCheckEnabledProvider.notifier).resolved();

        expect(installPrefs.enabled, isNull, reason: 'a true was written in');
      },
    );

    test('the old stamp is carried, so the throttle is not reset', () async {
      final earlier = DateTime(2026, 8, 26, 9);
      SharedPreferences.setMockInitialValues({
        kUpdateLastCheckPrefKey: earlier.millisecondsSinceEpoch,
      });
      final container = withInstallPrefs();
      addTearDown(container.dispose);
      final asked = <Uri>[];

      await container
          .read(appUpdateProvider.notifier)
          .checkIfDue(
            now: earlier.add(const Duration(hours: 1)),
            checker: answering(body, asked: asked),
          );

      expect(
        asked,
        isEmpty,
        reason: 'the upgrade reset the daily throttle and let a check out',
      );
    });

    test('and a later stamp already here is not moved backwards', () async {
      final earlier = DateTime(2026, 8, 26, 9);
      final later = DateTime(2026, 8, 26, 20);
      installPrefs.lastCheck = later;
      SharedPreferences.setMockInitialValues({
        kUpdateLastCheckPrefKey: earlier.millisecondsSinceEpoch,
      });
      final container = withInstallPrefs();
      addTearDown(container.dispose);

      await container.read(updateCheckEnabledProvider.notifier).resolved();

      expect(installPrefs.lastCheck, later);
    });

    test('running it again takes nothing away', () async {
      // There is no "already migrated" marker: the carry is idempotent by
      // construction, and a marker that guards nothing is persisted state that
      // can be wrong. What must hold is this — somebody who turns checks back
      // ON keeps them on, however many times the carry runs.
      SharedPreferences.setMockInitialValues({
        kUpdateCheckEnabledPrefKey: false,
      });
      final first = withInstallPrefs();
      await first.read(updateCheckEnabledProvider.notifier).resolved();
      first.dispose();
      expect(installPrefs.enabled, isFalse);

      installPrefs.enabled = true;
      final second = withInstallPrefs();
      addTearDown(second.dispose);

      await second.read(updateCheckEnabledProvider.notifier).resolved();

      expect(installPrefs.enabled, isTrue);
    });

    test('a stamp that is NEWER than the one here moves it forward', () async {
      // The other direction of the same rule. Without it an upgrade could
      // leave the throttle believing the last check was older than it was, and
      // let one out early.
      final older = DateTime(2026, 8, 26, 9);
      final newer = DateTime(2026, 8, 26, 20);
      installPrefs.lastCheck = older;
      SharedPreferences.setMockInitialValues({
        kUpdateLastCheckPrefKey: newer.millisecondsSinceEpoch,
      });
      final container = withInstallPrefs();
      addTearDown(container.dispose);

      await container.read(updateCheckEnabledProvider.notifier).resolved();

      expect(installPrefs.lastCheck, newer);
    });
  });

  group('a store that cannot be read', () {
    // The one setting here stops a packet. A file that is THERE and does not
    // parse may be somebody's opt-out that this process cannot read, and
    // reading it as "no opt-out" is how a choice is lost by accident
    // (report16 XV-14).
    test('is treated as an opt-out, not as a fresh install', () async {
      File(InstallUpdatePrefs.pathIn(support.path))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('{"enabled": fal');

      expect(installPrefs.enabled, isFalse);

      final container = withInstallPrefs();
      addTearDown(container.dispose);
      final asked = <Uri>[];
      await container
          .read(appUpdateProvider.notifier)
          .checkIfDue(checker: answering(body, asked: asked));

      expect(asked, isEmpty, reason: 'a corrupt store asked github.com');
    });

    test('a store deleted after being corrupt is a fresh install again', () {
      // The flag must come DOWN when the file is gone, or one bad read makes
      // this instance answer "opted out" for the rest of its life.
      final file = File(InstallUpdatePrefs.pathIn(support.path))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('not json at all');
      expect(installPrefs.enabled, isFalse);

      file.deleteSync();

      expect(installPrefs.enabled, isNull);
    });

    test('a write that cannot land says so, and is not silently kept', () {
      // A read-only support directory: the file cannot be written, and both
      // things it holds stop meaning what the caller thinks. An opt-out that
      // is not on disk is back to "on" at the next launch — a request to
      // github.com the person believed they had stopped (report17 XV17-M2).
      final locked = Directory('${support.path}/locked')..createSync();
      final prefs = InstallUpdatePrefs('${locked.path}/xveil.install.json');
      expect(
        prefs.setEnabled(false),
        isTrue,
        reason: 'premise: an ordinary write does land',
      );

      Process.runSync('chmod', ['0500', locked.path]);
      addTearDown(() => Process.runSync('chmod', ['0700', locked.path]));

      expect(
        prefs.setEnabled(true),
        isFalse,
        reason: 'a write that could not reach the disk reported success',
      );
    });

    test('a check stamp that could not be written still holds this session', () {
      // The other half. A stamp that is forgotten because it could not be
      // written makes every launch — and every check within one long session —
      // ask github.com again, which is the exact traffic the interval exists
      // to prevent.
      final locked = Directory('${support.path}/locked-stamp')..createSync();
      final prefs = InstallUpdatePrefs('${locked.path}/xveil.install.json');
      Process.runSync('chmod', ['0500', locked.path]);
      addTearDown(() => Process.runSync('chmod', ['0700', locked.path]));

      final at = DateTime(2026, 8, 27, 12);
      prefs.lastCheck = at;

      expect(
        prefs.lastCheck,
        at,
        reason: 'the stamp was forgotten, so the next launch asks again',
      );
      expect(
        File('${locked.path}/xveil.install.json').existsSync(),
        isFalse,
        reason: 'the fixture is not read-only, so this test proves nothing',
      );
    });

    test('the write goes through a temp and a rename', () {
      // Structural, and this is why: what it buys is that a crash IN THE
      // MIDDLE of a write leaves the old file rather than half a new one, and
      // a crash is not something a test can stage here. `writeAsStringSync`
      // truncates first, so writing in place is the version where an
      // interrupted save becomes an unreadable store — which now reads as an
      // opt-out nobody chose.
      final source = File(
        'lib/data/update/install_prefs.dart',
      ).readAsStringSync();
      final body = source.substring(source.indexOf('bool _write('));

      expect(body, contains('.tmp'));
      expectBefore(body, 'writeAsStringSync', 'renameSync(path)');
    });

    test('a write leaves no half-written file behind', () async {
      // `writeAsStringSync` truncates first, so a crash in the middle leaves
      // something unparseable — which is now read as an opt-out, and would be
      // one nobody chose.
      installPrefs.enabled = true;
      installPrefs.lastCheck = DateTime(2026, 8, 26);

      final left = Directory(
        support.path,
      ).listSync().map((e) => e.path.split('/').last).toList();

      expect(left, ['xveil.install.json'], reason: 'a temp was left behind');
      expect(installPrefs.enabled, isTrue);
    });

    test('and a write repairs a store that was unreadable', () async {
      File(InstallUpdatePrefs.pathIn(support.path))
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('not json at all');
      expect(installPrefs.enabled, isFalse);

      installPrefs.enabled = true;

      expect(
        installPrefs.enabled,
        isTrue,
        reason: 'the store stayed unreadable after being rewritten',
      );
    });
  });
  // ── report15 X15-L11 — two paths to the network, and neither knew ─────────

  /// A checker whose answer arrives only when the test says so.
  AppUpdateChecker gated(String text, Future<void> gate) => AppUpdateChecker(
    running: '0.13.3+11',
    fetcher: (uri) async {
      await gate;
      return text;
    },
  );

  test(
    'a slow automatic check does not erase what a manual one found',
    () async {
      installPrefs.enabled = true;
      // The automatic look starts first and finishes LAST, with nothing to
      // offer. It used to write that over the release the person had just found
      // by pressing Check.
      final container = withInstallPrefs();
      addTearDown(container.dispose);
      final controller = container.read(appUpdateProvider.notifier);
      final release = Completer<void>();

      const nothing =
          '{"tag_name":"v0.0.1","html_url":"$page",'
          '"draft":false,"prerelease":false}';

      final automatic = controller.checkIfDue(
        checker: gated(nothing, release.future),
      );
      // Starts second, answers first.
      final found = await controller.checkNow(checker: answering(body));
      expect(found, isNotNull, reason: 'premise: the manual look found one');
      expect(container.read(appUpdateProvider), isNotNull);

      release.complete();
      await automatic;

      expect(
        container.read(appUpdateProvider),
        isNotNull,
        reason: 'the older look answered last and took the offer with it',
      );
    },
  );

  test('and the newest look wins when it is the automatic one', () async {
    installPrefs.enabled = true;
    // The mirror image: the manual look starts first and answers last. Its
    // answer is the older question's, so it must not take the state.
    final container = withInstallPrefs();
    addTearDown(container.dispose);
    final controller = container.read(appUpdateProvider.notifier);
    final release = Completer<void>();

    final manual = controller.checkNow(checker: gated(body, release.future));
    await controller.checkIfDue(checker: answering(body));
    expect(container.read(appUpdateProvider), isNotNull, reason: 'premise');
    controller.dismiss();
    expect(controller.bannerDismissedFor('v9.9.9'), isTrue, reason: 'premise');

    release.complete();
    await manual;

    expect(
      controller.bannerDismissedFor('v9.9.9'),
      isTrue,
      reason: 'a superseded look put back a banner that was dismissed after it',
    );
  });

  test(
    'a look that could not reach the feed does not erase a standing offer',
    () async {
      // "Could not ask" is not evidence that the release stopped existing. The
      // screen still needs to know the attempt failed, which is a different
      // question from what to offer.
      final container = withInstallPrefs();
      addTearDown(container.dispose);
      final controller = container.read(appUpdateProvider.notifier);

      await controller.checkNow(checker: answering(body));
      expect(container.read(appUpdateProvider), isNotNull, reason: 'premise');

      final offline = AppUpdateChecker(
        running: '0.13.3+11',
        fetcher: (uri) async => throw const SocketException('offline'),
      );
      await controller.checkNow(checker: offline);

      expect(
        container.read(appUpdateProvider),
        isNotNull,
        reason: 'a failed request was read as "there is nothing"',
      );
      expect(
        controller.lastReached,
        isFalse,
        reason: 'and the screen must know',
      );
    },
  );

  test(
    'CONTROL: a look that DID reach and found nothing clears the offer',
    () async {
      // Vacuity guard for the rule above: refusing to clear on every failure
      // would leave a stale offer standing after the release was withdrawn.
      final container = withInstallPrefs();
      addTearDown(container.dispose);
      final controller = container.read(appUpdateProvider.notifier);

      await controller.checkNow(checker: answering(body));
      expect(container.read(appUpdateProvider), isNotNull, reason: 'premise');

      const older =
          '{"tag_name":"v0.0.1","html_url":"$page",'
          '"draft":false,"prerelease":false}';
      await controller.checkNow(checker: answering(older));

      expect(container.read(appUpdateProvider), isNull);
      expect(controller.lastReached, isTrue);
    },
  );
}
