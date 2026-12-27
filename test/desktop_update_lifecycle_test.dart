import 'dart:async';
import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/data/node/mesh_dht.dart';
import 'package:xveil/data/update/desktop_channel.dart';
import 'package:xveil/data/update/install_prefs.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/app_update_controller.dart';
import 'package:xveil/state/desktop_updates.dart';

class _Store extends InstallUpdatePrefs {
  _Store(super.path);
  bool writable = true;
  @override
  bool configureDesktop({required bool dht, required bool automatic}) =>
      writable && super.configureDesktop(dht: dht, automatic: automatic);
}

class _App extends AppController {
  @override
  AppState build() => const AppState(AppPhase.ready);
  @override
  bool get activeIsAnonymous => false;
  void unlockTest() => state = const AppState(AppPhase.ready);
  void lockTest() => state = const AppState(AppPhase.locked);
}

class _Host implements DesktopHost {
  var began = Completer<void>();
  var reply = Completer<({String status, String? version})>();
  int cancels = 0;
  int checks = 0;
  @override
  Future<void> ready() async {}
  @override
  Future<void> cancel() async {
    cancels++;
  }

  @override
  Future<bool> restart(String pending) async => false;
  @override
  Future<({String status, String? version})> check(List<DhtEndpoint> peers) {
    checks++;
    if (!began.isCompleted) began.complete();
    return reply.future;
  }
}

void main() {
  late _Store prefs;
  late _Host host;
  late _App app;
  late DesktopUpdates manager;
  late ProviderContainer container;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    prefs = _Store(InstallUpdatePrefs.pathIn(dir.path));
    host = _Host();
    app = _App();
    manager = DesktopUpdates(host: host);
    container = ProviderContainer(
      overrides: [
        installUpdatePrefsProvider.overrideWith((_) async => prefs),
        appControllerProvider.overrideWith(() => app),
        desktopUpdates.overrideWith(() => manager),
      ],
    );
    addTearDown(container.dispose);
    container.read(desktopUpdates);
    await container.pump();
  });
  test('failed opt-out still suppresses automatic checks until exit', () async {
    expect(await manager.configure(discovery: true, auto: true), isTrue);
    prefs.writable = false;
    expect(await manager.configure(discovery: false, auto: false), isFalse);
    expect(manager.automatic, isFalse);
    expect(manager.dht, isFalse);
    await manager.check();
    expect(host.checks, 0);
  });
  test(
    'locking cancels the request and a late download cannot become ready',
    () async {
      final pending = manager.check(manual: true);
      await host.began.future;
      app.lockTest();
      await container.pump();
      host.reply.complete((status: 'downloaded', version: '1.2.3'));
      await pending;
      expect(host.cancels, 1);
      expect(container.read(desktopUpdates), DesktopPhase.idle);
      expect(manager.version, isNull);
    },
  );
  test('a late reply cannot disable cancellation after unlock', () async {
    final old = manager.check(manual: true);
    await host.began.future;
    final lateReply = host.reply;
    app.lockTest();
    await container.pump();
    app.unlockTest();
    await container.pump();
    host.began = Completer<void>();
    host.reply = Completer<({String status, String? version})>();
    final fresh = manager.check(manual: true);
    await host.began.future;
    lateReply.complete((status: 'current', version: null));
    await old;
    expect(container.read(desktopUpdates), DesktopPhase.checking);
    app.lockTest();
    await container.pump();
    host.reply.complete((status: 'downloaded', version: '1.2.3'));
    await fresh;
    expect(host.cancels, 2);
    expect(container.read(desktopUpdates), DesktopPhase.idle);
    expect(manager.version, isNull);
  });
}
