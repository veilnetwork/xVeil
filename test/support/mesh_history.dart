// Device-history probe shared by the Android package and the Mac test.
import 'dart:ffi';
import 'dart:typed_data';
import 'dart:ui' show Locale;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/node/embedded_node.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/transport/veil_flutter_transport.dart';
import 'package:xveil/domain/call_log.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/device_history_ask.dart';
import 'package:xveil/state/app_controller.dart'
    show sessionWorkIdentityProvider;
import 'package:xveil/state/call_log.dart';
import 'package:xveil/state/cloud_document_providers.dart';
import 'package:xveil/state/device_sync_bridge.dart';
import 'package:xveil/state/group_service_providers.dart';
import 'package:xveil/state/locale_controller.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/providers.dart';
import 'package:xveil/state/reactions_visibility_controller.dart';

final _contact = NodeId.fromHex('ac' * 32);
const _readAt = 1790000000000;

class MeshHistory {
  MeshHistory._(this.scope, this.group);
  final ProviderContainer scope;
  final GroupService group;

  // Use the application's live and cold-start projections. Only node setup,
  // the unlocked profile and the transport belong to the stand.
  static Future<MeshHistory> open(
    DynamicLibrary lib,
    String toml,
    NodeId device,
    VeilFlutterTransport client,
    HiddenVolumeStorage store,
    MessagingService chat, {
    SharedPreferences? preferences,
  }) async {
    await store.saveNodeConfig(toml);
    final signer = NativeGroupSigner(
      identityToml: toml,
      selfId: device,
      lib: lib,
      selfPubKey: EmbeddedNode.signMessage(
        toml,
        Uint8List.fromList([1]),
        lib: lib,
      ).publicKey,
    );
    final scope = ProviderContainer(
      overrides: [
        sessionWorkIdentityProvider.overrideWithValue(device),
        storageProvider.overrideWithValue(store),
        veilTransportProvider.overrideWithValue(client),
        messagingServiceProvider.overrideWithValue(chat),
        cloudDocumentReplicationServiceProvider.overrideWithValue(null),
        groupSignerProvider.overrideWith((_) async => signer),
        prefsProvider.overrideWith(
          (_) async => preferences ?? await SharedPreferences.getInstance(),
        ),
      ],
    );
    try {
      await scope.read(groupSignerProvider.future);
      final group = scope.read(groupServiceProvider)!;
      if (await group.resolveMyDevice() != device) {
        throw StateError('physical id');
      }
      scope.read(deviceSyncBridgeProvider);
      return MeshHistory._(scope, group);
    } catch (_) {
      scope.dispose();
      rethrow;
    }
  }

  Future<void> setLocale() =>
      scope.read(localeProvider.notifier).setLocale(const Locale('ru'));
  bool get russian => scope.read(localeProvider)?.languageCode == 'ru';
  Future<void> hideReactions() =>
      scope.read(showReactionsProvider.notifier).set(false);
  bool get reactionsHidden => !scope.read(showReactionsProvider);

  Future<bool> request(NodeId source) => group.postDeviceEvent(
    DeviceHistoryAsk(
      fromDeviceHex: source.hex,
      peers: [_contact.hex],
      files: false,
    ).toEvent(
      byDeviceHex: group.selfId.hex,
      tsMs: DateTime.now().millisecondsSinceEpoch,
    ),
  );

  // Append directly to the fixture, bypassing live emit. Only a history
  // response can make the new row appear in the phone's conversation.
  static Future<void> seed(
    HiddenVolumeStorage store, {
    bool extra = false,
  }) async {
    if (!extra) {
      await store.upsertContact(
        Contact(nodeId: _contact, name: 'История', pinned: true),
      );
      await store.appendCallLogEntry(
        CallLogEntry(
          id: 'mesh-history-call',
          peerHex: _contact.hex,
          outgoing: false,
          video: true,
          outcome: CallLogOutcome.completed,
          atMs: _readAt - 4000,
          durationSec: 83,
        ),
        cap: 200,
      );
    }
    for (final n in extra ? [3] : [1, 2]) {
      await store.appendMessage(
        Message(
          id: 'mesh-history-$n',
          conversationId: _contact.hex,
          direction: MessageDirection.incoming,
          body: 'Сообщение $n',
          timestamp: DateTime.fromMillisecondsSinceEpoch(
            _readAt - 2500 + n * 1000,
          ),
          author: _contact.hex,
          seq: n,
          readSequencePortable: true,
        ),
      );
    }
    if (!extra) {
      await store.setReadMarker(_contact.hex, _readAt);
      await store.setReadPosition(_contact.hex, _contact.hex, 2);
    }
  }

  Future<void> updateOnPhone() async {
    final chat = scope.read(messagingServiceProvider);
    await chat.markRead(_contact.hex);
    await chat.setContactName(_contact, 'С телефона');
    await scope
        .read(callLogStoreProvider)
        .add(
          CallLogEntry(
            id: 'mesh-phone-call',
            peerHex: _contact.hex,
            outgoing: true,
            video: false,
            outcome: CallLogOutcome.busy,
            atMs: _readAt + 1000,
          ),
        );
  }

  static Future<String?> mismatch(
    HiddenVolumeStorage store,
    int count, {
    bool updated = false,
  }) async {
    final contact = await store.getContact(_contact);
    if (contact?.status != ContactStatus.accepted ||
        contact?.name != (updated ? 'С телефона' : 'История') ||
        contact?.pinned != true) {
      return 'contact';
    }
    final rows = await store.loadMessages(_contact.hex);
    if (rows.length != count) return 'messages ${rows.length}/$count';
    for (var n = 1; n <= count; n++) {
      final match = rows.where((row) => row.id == 'mesh-history-$n');
      if (match.length != 1 ||
          match.single.body != 'Сообщение $n' ||
          match.single.direction != MessageDirection.incoming ||
          match.single.author != _contact.hex ||
          match.single.seq != n) {
        return 'message $n';
      }
    }
    if (await store.readMarker(_contact.hex) != _readAt + (updated ? 500 : 0)) {
      return 'watermark';
    }
    if ((await store.readPositions(_contact.hex))?[_contact.hex] !=
        (updated ? 3 : 2)) {
      return 'position';
    }
    final unread = await store.loadUnreadMessages(_contact.hex);
    if (updated || count == 2) {
      if (unread.isNotEmpty) return 'unexpected unread';
    } else if (unread.length != 1 || unread.single.id != 'mesh-history-3') {
      return 'missing unread';
    }
    final calls = await store.callLogEntries();
    if (calls.length != (updated ? 2 : 1)) return 'call count';
    if (updated) {
      final phone = calls.first;
      if (phone.id != 'mesh-phone-call' ||
          phone.peerHex != _contact.hex ||
          phone.outcome != CallLogOutcome.busy ||
          phone.video ||
          !phone.outgoing ||
          phone.atMs != _readAt + 1000) {
        return 'phone call';
      }
    }
    final call = calls.last;
    if (call.id != 'mesh-history-call' ||
        call.peerHex != _contact.hex ||
        call.outcome != CallLogOutcome.completed ||
        !call.video ||
        call.outgoing ||
        call.durationSec != 83 ||
        call.atMs != _readAt - 4000) {
      return 'call';
    }
    return null;
  }
}
