@Timeout(Duration(minutes: 10))
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:veil_flutter/veil_flutter.dart' as veil;
import 'package:xveil/core/clipboard_secret.dart';
import 'package:xveil/data/transport/device_link_invite.dart';
import 'package:xveil/data/transport/device_pairing_lan.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/device_link.dart';
import 'package:xveil/domain/device_pairing.dart';
import 'package:xveil/domain/device_sync.dart';
import 'package:xveil/features/settings/devices_screen.dart';
import 'package:xveil/l10n/app_localizations.dart';
import 'package:xveil/state/group_service.dart';

import 'device_fixture.dart';
import 'e2e_env.dart';

/// Only the camera decoder boundary is supplied by this test. Both linking
/// sheets, the QR payload, encrypted LAN exchange, approval and native
/// identity adoption run through the application's actual widgets/services.
class _ScannedQr extends NavigatorObserver {
  String? nextResult;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    final result = nextResult;
    if (result != null) E2eLog.line('QR_UI_SCAN_ROUTE=${route.runtimeType}');
    if (result == null || route is! MaterialPageRoute<String>) return;
    nextResult = null;
    scheduleMicrotask(() => navigator!.pop(result));
  }
}

/// UI-originated work belongs to the widget clock. Continue pumping while the
/// real native/storage teardown joins it, rather than waiting on that work
/// with the fake clock stopped inside runAsync.
Future<void> _finishWithFrames(
  WidgetTester tester,
  Future<void> Function() task,
) async {
  var done = false;
  Object? error;
  StackTrace? stack;
  await tester.runAsync(() async {
    unawaited(
      Future<void>.sync(task).then(
        (_) {
          done = true;
        },
        onError: (Object failure, StackTrace trace) {
          error = failure;
          stack = trace;
          done = true;
        },
      ),
    );
  });
  final watch = Stopwatch()..start();
  while (!done && watch.elapsed < const Duration(minutes: 3)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  if (!done) throw TimeoutException('UI-owned native teardown did not finish');
  if (error != null) Error.throwWithStackTrace(error!, stack!);
}

void main() async {
  final gate = E2eGate.read();
  final lan = gate.enabled ? await localPairingAddresses() : <String>[];
  for (final input in [
    'scan',
    'paste',
    'paste-standalone',
    'paste-skew',
    'paste-skew-owner-ahead',
    'manual-skew',
    'manual-skew-owner-ahead',
  ]) {
    final ownerAhead = input.endsWith('-owner-ahead');
    final manual = input.startsWith('manual-skew');
    final skewed = manual || input.startsWith('paste-skew');
    testWidgets(
      'one QR links a certificate identity through both UI sheets ($input)',
      (tester) async {
        const skew = Duration(days: 3650);
        DateTime aClock() => DateTime.now().add(ownerAhead ? skew : -skew);
        DateTime bClock() => DateTime.now().add(ownerAhead ? -skew : skew);
        final fleet = await tester.runAsync(
          () => E2eFleet.start(
            gate: gate,
            labels: const ['A', 'B', 'C'],
            wallClocks: skewed ? {'A': aClock, 'B': bClock} : const {},
          ),
        );
        final f = fleet!;
        final evidence = Platform.environment['XVEIL_E2E_EVIDENCE_DIR'];
        if (evidence != null) {
          await tester.runAsync(
            () => File(
              '$evidence/fleet-private.json',
            ).writeAsString(jsonEncode({'root': f.root.path})),
          );
        }
        final a = f.a;
        final b = input == 'paste-standalone' ? f.c : f.b;
        final peer = input == 'paste-standalone' ? f.b : f.c;
        final restartCalled = Completer<void>();
        final restarted = Completer<bool>();
        final scan = _ScannedQr();
        const sourceKey = ValueKey('source-device-ui');
        const targetKey = ValueKey('target-device-ui');
        var closed = false;
        Future<void> closeStand() async {
          if (closed) return;
          closed = true;
          if (!restarted.isCompleted) restarted.complete(false);
          await tester.pumpWidget(const SizedBox.shrink());
          await _finishWithFrames(tester, f.dispose);
          if (manual) await tester.pump(kClipboardSecretLifetime);
          await tester.binding.setSurfaceSize(null);
        }

        addTearDown(closeStand);
        await tester.binding.setSurfaceSize(const Size(1600, 1100));
        final sourceIdentity = a.identityNodeId;
        final originalTargetIdentity = b.identityNodeId;
        final sourceDevice = a.deviceNodeId, targetDevice = b.deviceNodeId;
        if (input == 'paste-standalone') {
          expect(
            await tester.runAsync(
              () => RealVeilStack.storedSovereignDocument(b.storage),
            ),
            isNotNull,
            reason:
                'an independently provisioned joining identity already has its own document',
          );
        }
        expect(originalTargetIdentity, isNot(sourceIdentity));
        await _finishWithFrames(tester, () async {
          await f.introduce(peer, a);
          expect(
            await peer.messaging.sendText(sourceIdentity, 'qr-ui-old-history'),
            isTrue,
          );
          await waitUntil(
            () async => (await a.conversation(
              peer.identityNodeId,
            )).contains('qr-ui-old-history'),
            what: 'source holds pre-link history',
          );
        });

        // Exercise the current certificate/code branch, retaining this fixture's
        // already-proven master identity instead of generating another owner.
        final exported = await tester.runAsync(() async {
          final pair = await a.groups!.exportRecoveryCertificate(
            a.identity.phrase,
          );
          expect(pair, isNotNull);
          expect(pair!.nodeId, sourceIdentity);
          await a.storage.storeFile(
            GroupService.kSovereignBundleSetting,
            pair.certificate,
            name: 'sovereign-credential',
          );
          expect(await a.groups!.sovereignCredentialKind(), 'certificate');
          return pair;
        });
        E2eLog.line('QR_UI_CERTIFICATE_READY');
        b.onHostedNodeReboot(() {
          if (!restartCalled.isCompleted) restartCalled.complete();
          return restarted.future;
        });

        Widget pane(E2eDevice device, Key key, {NavigatorObserver? observer}) =>
            Expanded(
              child: RepaintBoundary(
                key: ValueKey('capture-${device.label}'),
                child: SizedBox(
                  key: key,
                  child: UncontrolledProviderScope(
                    container: device.container,
                    child: MaterialApp(
                      localizationsDelegates: AppL10n.localizationsDelegates,
                      supportedLocales: AppL10n.supportedLocales,
                      navigatorObservers: [?observer],
                      home: const DevicesScreen(),
                    ),
                  ),
                ),
              ),
            );
        Future<void> show({bool target = true}) => tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Row(
              children: [
                pane(a, sourceKey),
                if (target)
                  pane(b, targetKey, observer: scan)
                else
                  const Expanded(child: SizedBox.shrink()),
              ],
            ),
          ),
        );
        Finder within(Key key, Finder finder) =>
            find.descendant(of: find.byKey(key), matching: finder);
        Future<void> until(bool Function() ready, String what) async {
          final watch = Stopwatch()..start();
          while (!ready() && watch.elapsed < const Duration(seconds: 60)) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 50)),
            );
            await tester.pump(const Duration(milliseconds: 50));
            final exception = tester.takeException();
            if (exception != null) throw exception;
          }
          if (!ready()) {
            E2eLog.line('QR_UI_SCAN_RETURNED=${scan.nextResult == null}');
          }
          expect(ready(), isTrue, reason: what);
        }

        Future<void> press(Key key, String label) async {
          await tester.pump();
          final finder = within(key, find.text(label));
          expect(finder, findsOneWidget);
          await tester.ensureVisible(finder);
          await until(
            () => finder.hitTestable().evaluate().isNotEmpty,
            'the action finishes entering the viewport: $label',
          );
          final buttons = find.ancestor(
            of: finder,
            matching: find.byWidgetPredicate(
              (widget) => widget is ButtonStyleButton,
            ),
          );
          if (buttons.evaluate().isNotEmpty) {
            expect(
              tester.widget<ButtonStyleButton>(buttons.first).onPressed,
              isNotNull,
              reason: 'the visible action must be enabled: $label',
            );
          }
          await tester.tap(finder);
          await tester.pump();
          // A modal's children exist before its entrance animation can be hit.
          // Pump the route transition explicitly; pumpAndSettle would also wait
          // for the linking screen's intentionally continuous progress spinner.
          await tester.pump(const Duration(milliseconds: 400));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }

        await show();
        final l = AppL10n.of(
          tester.element(within(sourceKey, find.byType(DevicesScreen))),
        );
        await until(
          () => within(
            sourceKey,
            find.widgetWithText(ListTile, l.devicesLinkNew),
          ).evaluate().any((e) => (e.widget as ListTile).enabled),
          'source linking action becomes ready',
        );
        await press(sourceKey, l.devicesLinkNew);
        await until(
          () =>
              within(sourceKey, find.byType(QrImageView)).evaluate().isNotEmpty,
          'source displays its one-QR pairing offer',
        );
        String? qr;
        DevicePairingCode? code;
        if (!manual) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await tester.pump(const Duration(milliseconds: 100));
          qr = await tester.runAsync(() async {
            final boundary = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(const ValueKey('capture-A')),
            );
            final image = await boundary.toImage(pixelRatio: 3);
            final png = await image.toByteData(format: ui.ImageByteFormat.png);
            image.dispose();
            final file = File('${f.root.path}/pairing-qr-private.png');
            await file.writeAsBytes(png!.buffer.asUint8List());
            try {
              final decoded = await Process.run('/usr/bin/swift', [
                'test/e2e/support/decode_qr.swift',
                file.path,
              ]);
              if (decoded.exitCode != 0) {
                final evidence = Platform.environment['XVEIL_E2E_EVIDENCE_DIR'];
                if (evidence != null) {
                  await file.copy('$evidence/qr-failure-private.png');
                }
                throw StateError(
                  'QR pixel decoder failed: ${decoded.exitCode} ${decoded.stderr}',
                );
              }
              return (decoded.stdout as String).trim();
            } finally {
              await file.delete();
            }
          });
          code = DevicePairingCode.parse(qr!);
          if (skewed) {
            final targetWall = bClock().millisecondsSinceEpoch;
            expect(
              code.expiresAt,
              ownerAhead ? greaterThan(targetWall) : lessThan(targetWall),
            );
            expect(code.requiresLiveProof, isTrue);
          }
          E2eLog.line('QR_UI_CODE_DECODED');
          expect(code.identity, sourceIdentity);
          expect(code.device.nodeId, sourceDevice);
        }

        await until(
          () => within(
            targetKey,
            find.widgetWithText(ListTile, l.devicesJoinExisting),
          ).evaluate().any((e) => (e.widget as ListTile).enabled),
          'target joining action becomes ready',
        );
        await press(targetKey, l.devicesJoinExisting);
        await until(
          () => within(
            targetKey,
            find.text(l.devicesPairScan),
          ).evaluate().isNotEmpty,
          'target loads its physical device key and opens the pairing sheet',
        );
        await tester.pump(const Duration(milliseconds: 400));
        final secret = within(
          sourceKey,
          find.byWidgetPredicate(
            (w) =>
                w is TextField &&
                w.decoration?.labelText == l.devicesRecoveryCode,
          ),
        );
        if (manual) {
          String? clipboard;
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(SystemChannels.platform, (
            call,
          ) async {
            if (call.method == 'Clipboard.setData') {
              clipboard = (call.arguments as Map)['text'] as String?;
            }
            if (call.method == 'Clipboard.getData') return {'text': clipboard};
            return null;
          });
          addTearDown(
            () => messenger.setMockMethodCallHandler(
              SystemChannels.platform,
              null,
            ),
          );
          await press(targetKey, l.devicesPairTabShow);
          await press(targetKey, l.actionCopy);
          final invite = DeviceLinkInvite.parse(clipboard!);
          expect(invite.supportsOnlineFreshness, isTrue);
          expect(invite.device.nodeId, targetDevice);
          await press(sourceKey, l.devicesPairTabScan);
          final targetInvite = within(
            sourceKey,
            find.byWidgetPredicate(
              (w) =>
                  w is TextField &&
                  w.decoration?.labelText == l.devicesTargetInvite,
            ),
          );
          await tester.enterText(targetInvite, clipboard!);
          await tester.enterText(secret, exported!.code);
          await press(sourceKey, l.devicesPrepare);
          await until(
            () => within(
              sourceKey,
              find.text(l.devicesSendSetup),
            ).evaluate().isNotEmpty,
            'the source issues the manually copied setup code',
          );
          await press(sourceKey, l.actionCopy);
          final token = DeviceLinkToken.parse(clipboard!);
          expect(token.isExpired(bClock().millisecondsSinceEpoch), !ownerAhead);
          expect(token.onlineOffer?.recipient, targetDevice);
          await tester.enterText(
            within(
              targetKey,
              find.byWidgetPredicate(
                (w) =>
                    w is TextField &&
                    w.decoration?.labelText == l.devicesJoinToken,
              ),
            ),
            clipboard!,
          );
          await press(targetKey, l.devicesPrepare);
          E2eLog.line('QR_UI_MANUAL_CODE_ENTERED');
        } else {
          if (input == 'scan') {
            scan.nextResult = qr;
            await press(targetKey, l.devicesPairScan);
          } else {
            final pastedCode = within(
              targetKey,
              find.byWidgetPredicate(
                (widget) =>
                    widget is TextField &&
                    widget.decoration?.labelText == l.devicesJoinToken,
              ),
            );
            await tester.enterText(pastedCode, qr!);
            await press(targetKey, l.devicesPrepare);
            expect(
              within(targetKey, find.text(l.devicesInvalidToken)),
              findsNothing,
              reason: 'a valid one-QR offer must also work when pasted',
            );
          }
          final safety = devicePairingSafetyCode(code!.ticket, targetDevice);
          await until(
            () => within(
              sourceKey,
              find.text(l.devicesPairCodesMatch),
            ).evaluate().isNotEmpty,
            'source sees the direct joining request',
          );
          expect(
            within(targetKey, find.text(l.devicesPairWait(safety))),
            findsOneWidget,
          );
          E2eLog.line('QR_UI_REQUEST_VISIBLE');
          expect(
            within(
              sourceKey,
              find.text(l.devicesPairRequest(targetDevice.short, safety)),
            ),
            findsOneWidget,
          );
          expect(
            b.identityNodeId,
            originalTargetIdentity,
            reason: 'an unapproved QR request must not adopt the identity',
          );

          await tester.enterText(secret, exported!.code);
          await tester.tap(within(sourceKey, find.byType(CheckboxListTile)));
          await tester.pump();
          expect(
            tester
                .widget<CheckboxListTile>(
                  within(sourceKey, find.byType(CheckboxListTile)),
                )
                .value,
            isTrue,
          );
          await press(sourceKey, l.devicesPrepare);
        }
        await until(
          () => restartCalled.isCompleted,
          'approved target persists adoption and requests a native restart',
        );
        E2eLog.line('QR_UI_RESTART_REQUESTED');
        await show(target: false);
        await _finishWithFrames(tester, b.restart);
        expect(b.identityNodeId, sourceIdentity);
        expect(b.deviceNodeId, targetDevice);
        E2eLog.line('QR_UI_NODE_RESTARTED');
        restarted.complete(true);
        if (manual) await press(sourceKey, l.devicesSendSetup);
        await until(
          () => within(sourceKey, find.byType(BottomSheet)).evaluate().isEmpty,
          'source sends its snapshot after the actual target restart',
        );
        E2eLog.line('QR_UI_SNAPSHOT_SENT');
        await _finishWithFrames(
          tester,
          () => waitUntil(
            () async => await b.groups!.deviceGroupIdHex() != null,
            what: 'target adopts the device group after the one-QR ceremony',
          ),
        );
        E2eLog.line('QR_UI_GROUP_ADOPTED');
        if (ownerAhead) {
          await _finishWithFrames(tester, () async {
            final source = a.groups!;
            final linked = b.groups!;
            expect(
              await source.announceCurrentIdentityDocument(
                a.stack,
                isCurrent: () => true,
              ),
              isTrue,
            );
            await waitUntil(
              () async => await linked.masterDeviceId() == sourceDevice,
              what:
                  'the slower linked device resolves the faster owner to its physical key',
            );
            expect(await linked.addressableOwnDevices(), [sourceDevice]);
            expect(await linked.isMyDeviceOrMaster(sourceDevice), isTrue);
            const routeProbe = DeviceSyncEvent(
              kind: DeviceSyncKind.settingSet,
              key: 'stand-owner-route',
              tsMs: 1,
              payload: {'v': true},
            );
            expect(await linked.postDeviceEvent(routeProbe), isTrue);
            await waitUntil(
              () async =>
                  (await source.deviceSyncState())[(
                    routeProbe.kind,
                    routeProbe.key,
                  )] !=
                  null,
              what:
                  'the physical owner receives a journal update from the slower device',
            );
          });
          E2eLog.line('QR_UI_SKEWED_OWNER_ROUTING_PASS');
          await closeStand();
          return;
        }
        if (input == 'paste-skew') {
          await _finishWithFrames(tester, () async {
            expect(
              await b.groups!.announceCurrentIdentityDocument(
                b.stack,
                isCurrent: () => true,
              ),
              isTrue,
            );
            await waitUntil(
              () async {
                final update = (await a.groups!.deviceDocumentAnnouncements())
                    .where((event) => event.key == targetDevice.hex)
                    .firstOrNull;
                return update != null &&
                    update.hasAdmittedDocumentPosition &&
                    update.tsMs >
                        aClock().millisecondsSinceEpoch +
                            kDeviceSyncClockSkew.inMilliseconds;
              },
              what:
                  'the slower device admits the linked writer document from twenty years ahead',
            );
          });
          E2eLog.line('QR_UI_SKEWED_DOCUMENT_DELIVERED');
        }
        await _finishWithFrames(tester, () async {
          expect(
            await a.groups!.deviceGroupIdHex(),
            await b.groups!.deviceGroupIdHex(),
          );
          for (final device in [a, b]) {
            final roster = {
              ...await device.groups!.addressableOwnDevices(),
              await device.groups!.resolveMyDevice(),
            };
            expect(
              roster,
              {sourceDevice, targetDevice},
              reason: 'the roster contains exactly the two physical devices',
            );
          }
        });
        await _finishWithFrames(
          tester,
          () => waitUntil(
            () async => (await b.conversation(
              peer.identityNodeId,
            )).contains('qr-ui-old-history'),
            what: 'the QR-linked device receives existing history',
          ),
        );
        await _finishWithFrames(tester, () async {
          expect(
            await peer.messaging.sendText(sourceIdentity, 'qr-ui-incoming'),
            isTrue,
          );
          expect(
            await a.messaging.sendText(peer.identityNodeId, 'qr-ui-outgoing'),
            isTrue,
          );
          await waitUntil(
            () async =>
                (await a.conversation(
                  peer.identityNodeId,
                )).contains('qr-ui-incoming') &&
                (await b.conversation(
                  peer.identityNodeId,
                )).contains('qr-ui-incoming') &&
                (await b.conversation(
                  peer.identityNodeId,
                )).contains('qr-ui-outgoing') &&
                (await peer.conversation(
                  sourceIdentity,
                )).contains('qr-ui-outgoing'),
            what: 'bidirectional traffic converges after UI-only linking',
          );
          for (final body in ['qr-ui-incoming', 'qr-ui-outgoing']) {
            final source = (await a.conversationRows(
              peer.identityNodeId,
            )).singleWhere((message) => message.body == body);
            final mirrored = (await b.conversationRows(
              peer.identityNodeId,
            )).singleWhere((message) => message.body == body);
            expect(mirrored.id, source.id);
          }
        });
        E2eLog.line('QR_UI_HISTORY_AND_DELIVERY_PASS');

        Future<void> verifyVisibleRosters() async {
          await show();
          await until(
            () => [sourceKey, targetKey].every(
              (key) =>
                  within(
                    key,
                    find.text(sourceDevice.short),
                  ).evaluate().isNotEmpty &&
                  within(
                    key,
                    find.text(targetDevice.short),
                  ).evaluate().isNotEmpty,
            ),
            'both device screens show both physical devices',
          );
          for (final key in [sourceKey, targetKey]) {
            final rows = within(
              key,
              find.byWidgetPredicate((widget) {
                if (widget is! ListTile || widget.leading is! Icon) {
                  return false;
                }
                final icon = (widget.leading as Icon).icon;
                return icon == Icons.devices ||
                    icon == Icons.phonelink_outlined;
              }),
            );
            expect(rows, findsNWidgets(2), reason: 'no temporary identity row');
          }
        }

        await verifyVisibleRosters();
        await show(target: false);
        await _finishWithFrames(tester, b.stop);
        await _finishWithFrames(tester, () async {
          expect(
            await a.messaging.sendText(peer.identityNodeId, 'qr-ui-offline-B'),
            isTrue,
          );
          await waitUntil(
            () async => (await peer.conversation(
              sourceIdentity,
            )).contains('qr-ui-offline-B'),
            what: 'C receives while B is stopped',
          );
          await peer.stop();
          await b.start();
          await waitUntil(
            () async => (await b.conversation(
              peer.identityNodeId,
            )).contains('qr-ui-offline-B'),
            what: 'restarted B recovers while C is offline',
          );
        });
        expect(b.identityNodeId, sourceIdentity);
        expect(b.deviceNodeId, targetDevice);
        // The pinned group snapshot intentionally carries an encrypted copy of
        // the recovery certificate. It must not grant master access without the
        // independent recovery code, which was typed only on the source screen.
        await tester.runAsync(() async {
          expect(await b.groups!.localSovereignBundle(), exported.certificate);
          final wrongCode = veil.generateSovereignRecoveryCode();
          expect(wrongCode, isNot(exported.code));
          await expectLater(
            b.groups!.openLocalSovereign(wrongCode),
            throwsA(isA<veil.VeilException>()),
          );
        });
        await verifyVisibleRosters();
        E2eLog.line('QR_UI_RECONNECT_PASS');
        E2eLog.line('QR_UI_PAIRING_PASS');
        await closeStand();
      },
      skip: !gate.enabled || lan.isEmpty || !Platform.isMacOS,
    );
  }
}
