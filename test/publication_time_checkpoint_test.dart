import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/node/publication_time_checkpoint.dart';

import 'support/fake_setting_storage.dart';

class _DelayedStorage extends FakeSettingStorage {
  final started = Completer<void>();
  final resume = Completer<void>();
  int writes = 0;

  @override
  Future<void> putSetting(String key, String value) async {
    if (++writes == 1) {
      started.complete();
      await resume.future;
    }
    await super.putSetting(key, value);
  }
}

void main() {
  test(
    'late sample is saved live and shutdown drains then saves newest sample',
    () async {
      final dir = await Directory.systemTemp.createTemp('publication-time-');
      addTearDown(() => dir.delete(recursive: true));
      final storage = _DelayedStorage();
      final checkpoint = await PublicationTimeCheckpoint.restore(
        dir.path,
        storage,
      );
      final file = File('${dir.path}/publication-time-v1');
      List<int> record(int n) => [
        ...ascii.encode('VPT1'),
        ...List.filled(72, n),
      ];
      late void Function() tick;
      late Timer timer;
      await runZoned(
        checkpoint.start,
        zoneSpecification: ZoneSpecification(
          createPeriodicTimer: (self, parent, zone, period, callback) {
            timer = parent.createPeriodicTimer(zone, period, callback);
            tick = () => callback(timer);
            return timer;
          },
        ),
      );
      addTearDown(timer.cancel);
      expect(storage.writes, 0);
      await file.writeAsBytes(record(1));
      tick();
      await storage.started.future.timeout(const Duration(seconds: 5));
      tick();
      await file.writeAsBytes(record(2));
      final closing = checkpoint.close();
      expect(timer.isActive, isFalse);
      storage.resume.complete();
      await closing;
      expect(storage.writes, 2);
      expect(base64Decode(storage.settings.values.single), record(2));
      await checkpoint.close();
      expect(storage.writes, 2);
    },
  );
}
