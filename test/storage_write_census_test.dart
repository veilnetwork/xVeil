import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:xveil/data/storage/kv_log_store.dart';
import 'package:xveil/data/storage/storage_write_census.dart';

void main() {
  test('storage census starts and resets an elapsed measurement', () async {
    StorageWriteCensus.reset();
    addTearDown(StorageWriteCensus.reset);
    expect(StorageWriteCensus.snapshot()['seconds'], 0);
    StorageWriteCensus.record([PutOp(Ns.settings, Uint8List(2), Uint8List(4))]);
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    final sample = StorageWriteCensus.snapshot();
    expect(sample['seconds'], greaterThanOrEqualTo(1));
    expect(sample['commits'], 1);
    expect(sample['totalPayloadBytes'], 6);
    StorageWriteCensus.reset();
    expect(StorageWriteCensus.snapshot()['seconds'], 0);
    expect(StorageWriteCensus.snapshot()['commits'], 0);
  });
}
