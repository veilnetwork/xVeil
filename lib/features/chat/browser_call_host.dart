import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import 'package:webview_flutter/webview_flutter.dart';
import 'package:webview_flutter_android/webview_flutter_android.dart';
import 'package:webview_flutter_wkwebview/webview_flutter_wkwebview.dart';

import '../../core/ids.dart';
import '../../domain/browser_call_signal.dart';
import '../../domain/chat.dart';
import '../../domain/p2p_policy.dart';
import '../../l10n/app_localizations.dart';
import '../../state/call_slot.dart';
import '../../state/incoming_call_policy.dart';
import '../../state/mac_media_permissions.dart';
import '../../state/messaging.dart';
import '../../state/p2p_policy_controller.dart';
import '../../state/providers.dart';
import '../../state/screen_lock_controller.dart';
import 'browser_call_page.dart';

/// The native call engine speaks a different media protocol. Only an open,
/// accepted conversation can host a direct WebRTC call with the web client.
class BrowserCallHost extends ConsumerStatefulWidget {
  const BrowserCallHost({
    super.key,
    required this.peer,
    required this.messaging,
    required this.child,
  });
  final NodeId peer;
  final MessagingService messaging;
  final Widget child;
  static bool get supported =>
      Platform.isAndroid || Platform.isMacOS || Platform.isIOS;

  @override
  BrowserCallHostState createState() => BrowserCallHostState();
}

class BrowserCallHostState extends ConsumerState<BrowserCallHost>
    with WidgetsBindingObserver {
  StreamSubscription<({NodeId peer, BrowserCallSignal signal})>? _events;
  Timer? _timeout;
  Timer? _check;
  WebViewController? _web;
  CallSlot? _slot;
  CallSlotLease? _lease;
  BrowserCallSignal? _ring;
  String? _proof;
  String? _id;
  bool _video = false;
  bool _ready = false;
  bool _visible = true;
  bool _stopped = false;
  Object? _session;
  Future<void> _outgoing = Future.value();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ref.listenManual(
      screenLockProvider.select((s) => s.locked || s.backgroundReentry),
      (_, locked) {
        if (locked) _end();
      },
    );
    _subscribe();
  }

  void _subscribe() {
    _events = widget.messaging.browserCalls.listen((event) {
      if (event.peer == widget.peer && _current) _receive(event.signal);
    }, onDone: _end);
  }

  @override
  void didUpdateWidget(BrowserCallHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.peer != widget.peer ||
        oldWidget.messaging != widget.messaging) {
      _events?.cancel();
      _end();
      _subscribe();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _visible =
        state != AppLifecycleState.paused &&
        state != AppLifecycleState.hidden &&
        state != AppLifecycleState.detached;
    if (!_visible) _end();
  }

  bool get _current {
    if (!mounted ||
        _stopped ||
        !_visible ||
        widget.messaging.isAnonymousIdentity ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    final lock = ref.read(screenLockProvider);
    return !lock.locked &&
        !lock.backgroundReentry &&
        identical(ref.read(messagingServiceProvider), widget.messaging);
  }

  bool _active(Object key) => _session == key && _current;

  Future<bool> _allowed(Object key) async {
    try {
      if (!_active(key)) return false;
      final storage = ref.read(storageProvider);
      final peer = widget.peer;
      if (_ring != null) {
        final policy = ref.read(incomingCallPolicyProvider);
        await policy.ready;
        if (!_active(key) || policy.value?.direct != true) return false;
      }
      // Read the stored preference too. The notifier can still be loading
      // its value on a cold start.
      final global = p2pGlobalPolicyFromName(
        await storage.getSetting(kP2PGlobalPolicySettingKey),
      );
      final contact = await storage.getContact(peer);
      if (!_active(key) ||
          contact?.status != ContactStatus.accepted ||
          !p2pPolicyAllows(
            global: global,
            override: contact?.p2pOverride ?? kDefaultContactP2POverride,
            contactKnown: true,
            contactAccepted: true,
            contactBlocked: false,
            localAnonymous: false,
          )) {
        return false;
      }
      final allowed = await ref
          .read(p2pPolicyProvider.notifier)
          .allowsPeer(peer);
      return allowed &&
          _active(key) &&
          identical(storage, ref.read(storageProvider)) &&
          (_ring == null ||
              ref.read(incomingCallPolicyProvider).value?.direct == true);
    } catch (_) {
      return false;
    }
  }

  void _receive(BrowserCallSignal m) {
    if (m.probe) return;
    if (_session == null) {
      if (m.kind != 'ring' || ref.read(callSlotProvider).owner != null) return;
      final key = _session = Object();
      _ring = m;
      _id = m.id;
      _video = m.video!;
      _proof = const Uuid().v4();
      _timeout = Timer(const Duration(seconds: 10), _end);
      _send(
        key,
        BrowserCallSignal.tryParse(
          jsonEncode({'v': 1, 'k': 'check', 'id': m.id, 'token': _proof}),
        )!,
      );
      return;
    }
    if (m.id != _id) return;
    if (!_ready) {
      if (m.kind == 'end' && (m.token == null || m.token == _proof)) {
        _end();
        return;
      }
      if (m.kind == 'live' &&
          m.token == _proof &&
          _lease == null &&
          _ring != null) {
        unawaited(_open(_session!));
      }
      return;
    }
    final key = _session!;
    unawaited(_deliver(key, m));
  }

  Future<void> _deliver(Object key, BrowserCallSignal m) async {
    if (!await _allowed(key)) {
      if (_session == key) _end();
      return;
    }
    try {
      if (!_active(key)) return;
      await _web?.runJavaScript('window.deliverCall(${jsonEncode(m.body)})');
    } catch (_) {
      if (_session == key) _end();
    }
  }

  void _send(Object key, BrowserCallSignal m) {
    _outgoing = _outgoing.then((_) async {
      if (!_active(key)) return;
      try {
        if (await widget.messaging.sendBrowserCallSignal(
          widget.peer,
          m,
          allows: () => _allowed(key),
          isCurrent: () => _active(key),
        )) {
          return;
        }
      } catch (_) {}
      if (_session == key) _end();
    });
  }

  /// Returns false only when the caller should use the native call service.
  Future<bool> tryDial(bool video, {required bool nativeAvailable}) async {
    if (!_current || _session != null) return true;
    if (ref.read(callSlotProvider).owner != null) return false;
    _video = video;
    final key = _session = Object();
    if (nativeAvailable) {
      final found = await widget.messaging.hasLiveBrowserCallPeer(
        widget.peer,
        video: video,
        allows: () => _allowed(key),
        isCurrent: () => _active(key),
      );
      if (!_active(key)) {
        if (_session == key) _end();
        return true;
      }
      if (!found) {
        _end();
        return false;
      }
    }
    unawaited(_open(key));
    return true;
  }

  void _fail(String text) {
    _end();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
    }
  }

  Future<void> _open(Object key) async {
    final l = AppL10n.of(context);
    _slot = ref.read(callSlotProvider);
    _lease = _slot!.acquire(CallSlotOwner.direct);
    if (_lease == null) {
      if (_ring == null) {
        _fail(l.callLocalBusy);
      } else {
        _end();
      }
      return;
    }
    _timeout?.cancel();
    _timeout = Timer(
      const Duration(seconds: 15),
      () => _fail(l.callConnectionFailed),
    );
    try {
      if (!await _allowed(key)) {
        if (_session != key) return;
        if (_ring != null || !_current) {
          _end();
          return;
        }
        _fail(l.callRequireP2P);
        return;
      }
      final wire = await rootBundle.loadString('browser/src/rtc-wire.js');
      final calls = await rootBundle.loadString('browser/src/web-calls.js');
      if (!_active(key)) {
        if (_session == key) _end();
        return;
      }
      final params = Platform.isAndroid
          ? const PlatformWebViewControllerCreationParams()
          : WebKitWebViewControllerCreationParams(
              allowsInlineMediaPlayback: true,
              mediaTypesRequiringUserAction: const {},
            );
      final web = WebViewController.fromPlatformCreationParams(
        params,
        onPermissionRequest: (request) => _permission(key, request),
      );
      _web = web;
      if (web.platform is AndroidWebViewController) {
        await (web.platform as AndroidWebViewController)
            .setMediaPlaybackRequiresUserGesture(false);
      }
      await web.setJavaScriptMode(JavaScriptMode.unrestricted);
      await web.setNavigationDelegate(
        NavigationDelegate(
          onNavigationRequest: (r) =>
              r.isMainFrame && r.url == 'https://xveil.invalid/'
              ? NavigationDecision.navigate
              : NavigationDecision.prevent,
        ),
      );
      await web.addJavaScriptChannel(
        'XVeilCall',
        onMessageReceived: (message) {
          if (_active(key)) _event(key, message.message);
        },
      );
      if (!_active(key)) {
        if (_session == key) _end();
        return;
      }
      setState(() {});
      await web.loadHtmlString(
        browserCallPage(wire, calls, locale: l.localeName),
        baseUrl: 'https://xveil.invalid/',
      );
    } catch (_) {
      if (_session == key) _fail(l.callConnectionFailed);
    }
  }

  Future<void> _permission(Object key, WebViewPermissionRequest request) async {
    var grant = false;
    try {
      const mic = WebViewPermissionResourceType.microphone;
      const camera = WebViewPermissionResourceType.camera;
      grant =
          _ready &&
          request.types.isNotEmpty &&
          request.types.every((t) => t == mic || (_video && t == camera)) &&
          await _allowed(key) &&
          (!request.types.contains(mic) ||
              await MacMediaPermissions.requestMicrophone()) &&
          _active(key) &&
          (!request.types.contains(camera) ||
              await MacMediaPermissions.requestCamera()) &&
          await _allowed(key);
    } catch (_) {}
    if (grant && _active(key)) {
      await request.grant();
    } else {
      await request.deny();
    }
  }

  void _event(Object key, String text) {
    if (text == '"unsupported"') {
      _fail(AppL10n.of(context).callConnectionFailed);
      return;
    }
    if (text == '"ready"' && !_ready) {
      _ready = true;
      _timeout?.cancel();
      _check = Timer.periodic(const Duration(seconds: 3), (_) async {
        if (!await _allowed(key) && _session == key) _end();
      });
      final args = jsonEncode([widget.peer.hex, _video, _id, _proof]);
      unawaited(
        _web!.runJavaScript('window.startCall(...$args)').catchError((
          Object _,
        ) {
          if (_session == key) _end();
        }),
      );
      return;
    }
    if (text == '"closed"') {
      unawaited(
        _outgoing.whenComplete(() {
          if (_session == key) _end();
        }),
      );
      return;
    }
    final m = BrowserCallSignal.tryParse(text);
    if (!_ready || m == null) return;
    if (_id == null && m.kind == 'ring' && m.video == _video) _id = m.id;
    if (_id == m.id) _send(key, m);
  }

  // Back and the title-bar close button must dismiss the remote ring too.
  // Stop capture synchronously in JS, then allow the final frame to drain.
  void _leave() {
    final web = _web;
    if (web == null || !_ready) {
      _end();
      return;
    }
    _timeout?.cancel();
    _timeout = Timer(const Duration(seconds: 2), _end);
    unawaited(
      web.runJavaScript('window.leaveCall()').catchError((Object _) {
        if (_web == web) _end();
      }),
    );
  }

  void _end() {
    _session = null;
    _timeout?.cancel();
    _check?.cancel();
    _ring = null;
    _proof = null;
    _id = null;
    _ready = false;
    _outgoing = Future.value();
    final web = _web, slot = _slot, lease = _lease;
    _web = null;
    _lease = null;
    _slot = null;
    if (web == null) {
      slot?.release(lease);
      return;
    }
    slot?.beginRelease(lease);
    unawaited(_shutdown(web, slot, lease));
    if (!_stopped && mounted) setState(() {});
  }

  Future<void> _shutdown(
    WebViewController web,
    CallSlot? slot,
    CallSlotLease? lease,
  ) async {
    try {
      await web
          .runJavaScript('window.stopCall?.()')
          .timeout(const Duration(seconds: 2));
    } catch (_) {
    } finally {
      slot?.release(lease);
    }
  }

  @override
  void dispose() {
    _stopped = true;
    WidgetsBinding.instance.removeObserver(this);
    _events?.cancel();
    _end();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final web = _web;
    final visible =
        web != null &&
        ModalRoute.isCurrentOf(context) == true &&
        !ref.watch(
          screenLockProvider.select((s) => s.locked || s.backgroundReentry),
        );
    if (!visible && web != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (_web == web) _end();
      });
    }
    return PopScope(
      canPop: !visible,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _leave();
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          ExcludeFocus(
            excluding: visible,
            child: Offstage(offstage: visible, child: widget.child),
          ),
          if (visible)
            Scaffold(
              appBar: AppBar(
                leading: IconButton(
                  onPressed: _leave,
                  icon: const Icon(Icons.close),
                ),
                title: Text(_video
                    ? AppL10n.of(context).callVideo
                    : AppL10n.of(context).callAudio),
              ),
              body: SafeArea(child: WebViewWidget(controller: web)),
            ),
        ],
      ),
    );
  }
}
