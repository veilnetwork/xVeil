// Only linked into the disposable mesh probe. Boot directly into its one
// unlocked test profile, reusing the services that negotiated the signed path.
import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:xveil/app.dart';
import 'package:xveil/core/ids.dart';
import 'package:xveil/data/storage/hidden_volume_storage.dart';
import 'package:xveil/data/veil_stack.dart';
import 'package:xveil/domain/chat.dart';
import 'package:xveil/domain/identity.dart';
import 'package:xveil/features/chat/chat_screen.dart';
import 'package:xveil/routing/router.dart';
import 'package:xveil/state/app_controller.dart';
import 'package:xveil/state/messaging.dart';
import 'package:xveil/state/network_observation.dart';
import 'package:xveil/state/nostr_chat.dart';
import 'package:xveil/state/p2p_endpoint_service.dart';
import 'package:xveil/state/providers.dart';

class _ReadyProfile extends AppController {
  _ReadyProfile(this.self);
  final NodeId self;

  @override
  AppState build() =>
      AppState(AppPhase.ready, identity: Identity(nodeId: self));

  @override
  bool get activeIsAnonymous => false;
}

class PhysicalApp {
  PhysicalApp({
    required RealVeilStack stack,
    required NodeId self,
    required this.peer,
    required HiddenVolumeStorage store,
    required MessagingService service,
    required NostrChats mail,
    required P2PEndpointService endpoints,
    Connectivity? testConnectivity,
  }) : scope = ProviderContainer(
         retry: (_, _) => null,
         overrides: [
           if (testConnectivity != null)
             networkConnectivityProvider.overrideWithValue(testConnectivity),
           appControllerProvider.overrideWith(() => _ReadyProfile(self)),
           prefsProvider.overrideWith((_) => SharedPreferences.getInstance()),
           storageProvider.overrideWithValue(store),
           singleSpaceStorageProvider.overrideWithValue(store),
           realStackProvider.overrideWith((_) => stack),
           sessionProvider.overrideWith((_) => null),
           messagingServiceProvider.overrideWithValue(service),
           nostrChatsProvider.overrideWithValue(mail),
           p2pEndpointServiceProvider.overrideWithValue(endpoints),
         ],
       );

  final ProviderContainer scope;
  final NodeId peer;
  final _key = GlobalKey();

  Future<void> open() async {
    runApp(
      UncontrolledProviderScope(
        container: scope,
        child: XVeilApp(key: _key),
      ),
    );
    await WidgetsBinding.instance.endOfFrame;
    scope.read(routerProvider).go('/chat/${peer.hex}');
    await WidgetsBinding.instance.endOfFrame;
  }

  bool get inChat {
    var found = false;
    void visit(Element element) {
      final widget = element.widget;
      if (widget is ChatScreen && widget.peerHex == peer.hex) found = true;
      if (widget is Offstage && widget.offstage) return;
      if (!found) element.visitChildren(visit);
    }

    _key.currentContext?.visitChildElements(visit);
    return found;
  }

  Future<void> queueText(String body) async {
    final stored = Completer<void>();
    final sent = scope
        .read(messagingServiceProvider)
        .sendText(peer, body, onStored: stored.complete);
    await Future.any([
      stored.future,
      sent.then((_) {
        if (!stored.isCompleted) throw StateError('text refused');
      }),
    ]).timeout(const Duration(seconds: 10));
  }

  Message? visible(String body) {
    if (!inChat) return null;
    final rows = scope.read(messagesProvider(peer.hex)).value;
    return rows?.where((row) => row.body == body).singleOrNull;
  }

  Future<void> close() async {
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
    scope.dispose();
  }
}
