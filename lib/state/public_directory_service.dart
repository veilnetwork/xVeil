import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../core/continuous_elapsed_clock.dart';
import '../core/ids.dart';
import '../core/error_journal.dart';
import '../data/node/space_discovery_transport.dart';
import '../domain/cloud_capability.dart';
import '../domain/public_directory_pointer.dart';
import '../domain/space_discovery.dart' show SpacePublicSignatureVerifier;
import '../domain/space_discovery_carrier.dart'
    show kSpaceDiscoveryCarrierLifetime;

/// The persisted + live state of this identity's one public directory.
class PublicDirectoryStatus {
  const PublicDirectoryStatus({
    this.folderId,
    this.shareId,
    this.link,
    this.title,
    this.lastPublishedAtMs,
    this.withdrawalPending = false,
    this.publicationPending = false,
    this.retiringShareId,
    this.retiringFolderId,
  });

  final String? folderId;
  final String? shareId;
  final String? link;
  final String? title;
  final int? lastPublishedAtMs;

  /// A durable intent to stop republishing and finish the local withdrawal.
  final bool withdrawalPending;
  final bool publicationPending;
  final String? retiringShareId;
  final String? retiringFolderId;

  bool get cleanupPending => retiringShareId != null;
  bool referencesFolder(String id) =>
      (isPublished && (folderId == null || folderId == id)) ||
      (cleanupPending && (retiringFolderId == null || retiringFolderId == id));

  bool get isPublished => link != null;

  Map<String, Object?> toJson() => {
    if (folderId != null) 'folderId': folderId,
    if (shareId != null) 'shareId': shareId,
    if (link != null) 'link': link,
    if (title != null) 'title': title,
    if (lastPublishedAtMs != null) 'ts': lastPublishedAtMs,
    if (withdrawalPending) 'withdrawalPending': true,
    if (publicationPending) 'publicationPending': true,
    if (retiringShareId != null) 'retiringShareId': retiringShareId,
    if (retiringFolderId != null) 'retiringFolderId': retiringFolderId,
  };

  PublicDirectoryStatus pendingWithdrawal() => PublicDirectoryStatus(
    folderId: folderId,
    shareId: shareId,
    link: link,
    title: title,
    lastPublishedAtMs: lastPublishedAtMs,
    withdrawalPending: true,
    publicationPending: publicationPending,
    retiringShareId: retiringShareId,
    retiringFolderId: retiringFolderId,
  );

  PublicDirectoryStatus confirmedPublication(int atMs) => PublicDirectoryStatus(
    folderId: folderId,
    shareId: shareId,
    link: link,
    title: title,
    lastPublishedAtMs: atMs,
    withdrawalPending: withdrawalPending,
    retiringShareId: retiringShareId,
    retiringFolderId: retiringFolderId,
  );

  PublicDirectoryStatus withoutRetirement() => PublicDirectoryStatus(
    folderId: folderId,
    shareId: shareId,
    link: link,
    title: title,
    lastPublishedAtMs: lastPublishedAtMs,
    withdrawalPending: withdrawalPending,
    publicationPending: publicationPending,
  );

  static PublicDirectoryStatus? fromJson(Object? value) {
    if (value is! Map) return null;
    if (value.isEmpty) return const PublicDirectoryStatus();
    if (value.keys.any(
      (key) => !const {
        'folderId',
        'shareId',
        'link',
        'title',
        'ts',
        'withdrawalPending',
        'publicationPending',
        'retiringShareId',
        'retiringFolderId',
      }.contains(key),
    )) {
      return null;
    }
    final link = value['link'];
    if (link is! String ||
        link.isEmpty ||
        (value['folderId'] != null && value['folderId'] is! String) ||
        (value['shareId'] != null && value['shareId'] is! String) ||
        (value['title'] != null && value['title'] is! String) ||
        (value['ts'] != null && value['ts'] is! int) ||
        (value['withdrawalPending'] != null &&
            value['withdrawalPending'] is! bool) ||
        (value['publicationPending'] != null &&
            value['publicationPending'] is! bool) ||
        (value['retiringShareId'] != null &&
            value['retiringShareId'] is! String) ||
        (value['retiringFolderId'] != null &&
            (value['retiringFolderId'] is! String ||
                value['retiringShareId'] == null)) ||
        (value['retiringShareId'] != null &&
            value['retiringShareId'] == value['shareId'])) {
      return null;
    }
    return PublicDirectoryStatus(
      folderId: value['folderId'] as String?,
      shareId: value['shareId'] as String?,
      link: link,
      title: value['title'] as String?,
      lastPublishedAtMs: value['ts'] as int?,
      withdrawalPending: value['withdrawalPending'] == true,
      publicationPending: value['publicationPending'] == true,
      retiringShareId: value['retiringShareId'] as String?,
      retiringFolderId: value['retiringFolderId'] as String?,
    );
  }
}

class PublicDirectoryPublishResult {
  const PublicDirectoryPublishResult({
    required this.accepted,
    required this.published,
    this.cleanupPending = false,
  });

  /// An accepted candidate remains owned by the directory, even if pending.
  /// The caller must not revoke it as though creation failed.
  final bool accepted;
  final bool published;
  final bool cleanupPending;
}

/// Publishes this identity's public file directory (a signed pointer to a
/// bearer folder link) and resolves anyone else's by nickname or nodeId.
///
/// One directory per identity: publishing replaces. The record lives on the
/// DHT for at most 2h, so a periodic republish keeps it alive while published.
/// Everything anonymity-relevant is delegated to the proven carrier + folder
/// share paths; this class only signs the pointer, keeps it fresh, and
/// verifies resolved records fail-closed.
class PublicDirectoryService {
  PublicDirectoryService({
    required SpaceDiscoveryTransport transport,
    required NodeId selfId,
    required Uint8List selfPublicKey,
    required ({Uint8List signature, Uint8List publicKey}) Function(Uint8List)
    sign,
    required SpacePublicSignatureVerifier verify,
    required Future<void> Function(String key, String value) putSetting,
    required Future<String?> Function(String key) getSetting,
    required Future<NodeId?> Function(String nickname) resolveNickname,
    Future<bool> Function(String shareId)? revokeShare,
    Future<HostedFolderLifetime> Function(String shareId, String link)?
    localFolderLifetime,
    DateTime Function()? now,
    Duration Function()? elapsed,
    Duration? republishEvery = const Duration(minutes: 90),
    Duration resolveTimeout = const Duration(seconds: 8),
    // ignore: prefer_initializing_formals
  }) : _transport = transport,
       // ignore: prefer_initializing_formals
       _selfId = selfId,
       _selfPublicKey = Uint8List.fromList(selfPublicKey),
       // ignore: prefer_initializing_formals
       _sign = sign,
       // ignore: prefer_initializing_formals
       _verify = verify,
       // ignore: prefer_initializing_formals
       _putSetting = putSetting,
       // ignore: prefer_initializing_formals
       _getSetting = getSetting,
       // ignore: prefer_initializing_formals
       _resolveNickname = resolveNickname,
       // ignore: prefer_initializing_formals
       _revokeShare = revokeShare,
       // ignore: prefer_initializing_formals
       _localFolderLifetime = localFolderLifetime,
       _now = now ?? DateTime.now,
       _elapsed = elapsed ?? startContinuousElapsedClock(),
       // ignore: prefer_initializing_formals
       _republishEvery = republishEvery,
       // ignore: prefer_initializing_formals
       _resolveTimeout = resolveTimeout;

  static const _settingKey = 'publicdir.published.v1';

  final SpaceDiscoveryTransport _transport;
  final NodeId _selfId;
  final Uint8List _selfPublicKey;
  final ({Uint8List signature, Uint8List publicKey}) Function(Uint8List) _sign;
  final SpacePublicSignatureVerifier _verify;
  final Future<void> Function(String, String) _putSetting;
  final Future<String?> Function(String) _getSetting;
  final Future<NodeId?> Function(String) _resolveNickname;

  /// Revokes the capability behind a published link. Returns whether the
  /// revocation actually landed — a false here used to be discarded, and the
  /// directory then forgot the share it had failed to revoke (report24 G3-3).
  final Future<bool> Function(String shareId)? _revokeShare;
  final Future<HostedFolderLifetime> Function(String, String)?
  _localFolderLifetime;
  final DateTime Function() _now;
  final Duration Function() _elapsed;
  final Duration? _republishEvery;
  final Duration _resolveTimeout;

  PublicDirectoryStatus _status = const PublicDirectoryStatus();
  final _statusChanges = StreamController<PublicDirectoryStatus>.broadcast();

  Stream<PublicDirectoryStatus> get statusChanges => _statusChanges.stream;

  void _setStatus(PublicDirectoryStatus value) {
    _status = value;
    if (!_statusChanges.isClosed) _statusChanges.add(value);
  }

  Timer? _timer;
  bool _started = false;
  bool _closed = false;
  bool _withdrawalIntentCommitted = false;
  bool _publicationIntentCommitted = false;
  int? _publicationSentAtMs;
  ({int issuedMs, Duration elapsed})? _lastPublished;
  bool _lifetimeDeferred = false;
  ({String shareId, String link, Future<HostedFolderLifetime> result})?
  _lifetimeRead;

  /// ONE queue for start, publish, republish, withdraw and close.
  ///
  /// The pointer and the folder share it hands out have to move through
  /// restore, replace and withdraw in a single linear order. Run them
  /// concurrently and the orders disagree: a restore still reading settings
  /// leaves `status` empty, so a delete that arrives meanwhile sees nothing
  /// published, skips the withdraw and drops the folder — and then the late
  /// restore republishes the pointer to a folder that is gone. The bearer
  /// share lives seven days by default, so whoever holds the link keeps
  /// reading data the UI says was deleted.
  Future<void> _tail = Future<void>.value();
  Future<void>? _republishFlight;
  Future<void>? _publishPending;
  static const publishTimeout = Duration(seconds: 15);

  /// The restore, so a second caller JOINS it instead of racing past it.
  Future<void>? _startFuture;

  /// Chain [op] after everything already queued.
  ///
  /// The tail swallows errors on purpose: a failed publish must not poison
  /// every later call with its exception, which would wedge the service for
  /// the life of the identity. The caller still sees the real result.
  Future<T> _serial<T>(Future<T> Function() op) {
    final result = _tail.then((_) => op());
    _tail = result.then((_) {}, onError: (_) {});
    return result;
  }

  PublicDirectoryStatus get status => _status;

  /// Load persisted state and, if published, republish now + arm the timer.
  ///
  /// Single-flight. This used to set `_started` before its first await and
  /// return, so a second caller was told the state was loaded while the read
  /// was still in flight.
  Future<void> start() {
    if (_closed) return Future<void>.value();
    return _startFuture ??= _serial(() => _startLocked());
  }

  /// Read a local snapshot without starting publication. Used also when
  /// the directory service is not ready but a caller needs to protect a
  /// potentially published folder from deletion.
  static Future<PublicDirectoryStatus> readSavedStatus(
    Future<String?> Function(String key) getSetting,
  ) async {
    final raw = await getSetting(
      _settingKey,
    ).timeout(const Duration(seconds: 5));
    if (raw == null) return const PublicDirectoryStatus();
    try {
      final parsed = PublicDirectoryStatus.fromJson(jsonDecode(raw));
      if (parsed == null) throw const FormatException('public directory state');
      return parsed;
    } on FormatException {
      // JSON errors can contain the original link.
      throw const FormatException('public directory state');
    }
  }

  Future<void> _startLocked({bool republishOnStart = true}) async {
    if (_started || _closed) return;
    final PublicDirectoryStatus restored;
    try {
      restored = await readSavedStatus(_getSetting);
    } catch (_) {
      // Never let an unreadable snapshot become an editable empty one.
      _startFuture = null;
      rethrow;
    }
    if (_closed) return;
    _setStatus(restored);
    _withdrawalIntentCommitted = restored.withdrawalPending;
    _publicationIntentCommitted = restored.publicationPending;
    _started = true;
    if (_status.isPublished) {
      if (_status.withdrawalPending) {
        try {
          await _withdrawLocked();
        } catch (error, stack) {
          _recordFailure('public-directory-withdraw', error, stack);
        }
      } else if (!await _checkOwnedLifetime()) {
        // Neither publish nor irreversibly withdraw on a temporary refusal.
      } else if (_status.publicationPending) {
        await _finishPublicationLocked();
      } else {
        await _finishRetirementLocked();
        if (republishOnStart) await _republish();
      }
      _armTimer();
    }
  }

  /// Compatibility result: true only for a confirmed publication.
  /// UI callers use [publishWithStatus] to distinguish a retained candidate
  /// from a rejected one.
  Future<bool> publish({
    required String folderId,
    required String shareId,
    required String link,
    required String title,
  }) async => (await publishWithStatus(
    folderId: folderId,
    shareId: shareId,
    link: link,
    title: title,
  )).published;

  Future<PublicDirectoryPublishResult> publishWithStatus({
    required String folderId,
    required String shareId,
    required String link,
    required String title,
  }) => _serial(() async {
    await _startLocked(republishOnStart: false);
    const rejected = PublicDirectoryPublishResult(
      accepted: false,
      published: false,
    );
    if (_closed) return rejected;
    if (_status.isPublished && !_status.withdrawalPending) {
      await _checkOwnedLifetime();
    }
    if (_closed) return rejected;
    final same = _status.shareId == shareId && _status.link == link;
    if (same && _lifetimeDeferred && !_status.withdrawalPending) {
      return const PublicDirectoryPublishResult(
        accepted: true,
        published: false,
      );
    }
    if (await _linkExpired(link)) return rejected;
    if (_status.withdrawalPending) {
      return same
          ? const PublicDirectoryPublishResult(accepted: true, published: false)
          : rejected;
    }
    if (same && !_status.publicationPending) {
      await _finishRetirementLocked();
      return PublicDirectoryPublishResult(
        accepted: true,
        published: true,
        cleanupPending: _status.cleanupPending,
      );
    }
    if (_status.publicationPending) {
      if (_status.shareId != shareId || _status.link != link) return rejected;
      return _finishPublicationLocked();
    }
    await _finishRetirementLocked();
    if (_status.cleanupPending) return rejected;
    final previous = _status;
    if (previous.isPublished &&
        previous.shareId == null &&
        _revokeShare != null) {
      return rejected;
    }
    final next = PublicDirectoryStatus(
      folderId: folderId,
      shareId: shareId,
      link: link,
      title: title,
      publicationPending: true,
      retiringShareId: previous.shareId == shareId ? null : previous.shareId,
      retiringFolderId: previous.shareId == null || previous.shareId == shareId
          ? null
          : previous.folderId,
    );
    try {
      await _persistStatus(next);
      _publicationIntentCommitted = true;
    } catch (error, stack) {
      _recordFailure('public-directory-publish-intent', error, stack);
      // A verified refusal leaves the previous publication unchanged. If
      // the actual setting cannot be established, retain the candidate
      // instead of permitting the caller to revoke a possible saved intent.
      try {
        final actual = await readSavedStatus(_getSetting);
        if (jsonEncode(actual.toJson()) == jsonEncode(previous.toJson())) {
          return rejected;
        }
      } catch (_) {}
      _publicationIntentCommitted = false;
    }
    _setStatus(next);
    _publicationSentAtMs = null;
    _lastPublished = null;
    _lifetimeDeferred = false;
    _armTimer();
    return _finishPublicationLocked();
  });

  Future<PublicDirectoryPublishResult> _finishPublicationLocked() async {
    const pending = PublicDirectoryPublishResult(
      accepted: true,
      published: false,
    );
    if (_closed || !_status.publicationPending || _status.withdrawalPending) {
      return pending;
    }
    try {
      if (!await _checkOwnedLifetime()) return pending;
      if (!_publicationIntentCommitted) {
        await _persistStatus(_status);
        _publicationIntentCommitted = true;
      }
      if (_publicationSentAtMs == null ||
          !_publishedRecently(kSpaceDiscoveryCarrierLifetime)) {
        if (!await _publishRecord(_status)) {
          _armTimer();
          return pending;
        }
        _publicationSentAtMs = _now().millisecondsSinceEpoch;
      }
      if (!await _checkOwnedLifetime()) return pending;
      final confirmed = _status.confirmedPublication(_publicationSentAtMs!);
      await _persistStatus(confirmed);
      _setStatus(confirmed);
      _publicationIntentCommitted = false;
      _publicationSentAtMs = null;
    } catch (error, stack) {
      _recordFailure('public-directory-publish-finish', error, stack);
      _armTimer();
      return pending;
    }
    await _finishRetirementLocked();
    _armTimer();
    return PublicDirectoryPublishResult(
      accepted: true,
      published: true,
      cleanupPending: _status.cleanupPending,
    );
  }

  Future<void> _finishRetirementLocked() async {
    final id = _status.retiringShareId;
    if (_closed ||
        id == null ||
        _status.publicationPending ||
        _status.withdrawalPending) {
      return;
    }
    if (!await _revoke(id)) {
      _armTimer();
      return;
    }
    final cleaned = _status.withoutRetirement();
    try {
      await _persistStatus(cleaned);
      _setStatus(cleaned);
    } catch (error, stack) {
      _recordFailure('public-directory-replacement-cleanup', error, stack);
      _armTimer();
    }
  }

  /// Stop publishing and revoke the underlying folder share so it no longer
  /// serves bytes. The DHT pointer record itself simply expires (there is no
  /// delete) within its ≤2h lifetime; nothing re-publishes it after this.
  Future<PublicDirectoryStatus> withdraw() => _serial(() async {
    await _startLocked(republishOnStart: false);
    return _withdrawLocked();
  });

  /// Withdraw ONLY if what is published is [folderId], as one queued step.
  ///
  /// The caller deleting a folder cannot ask `status` and then decide: the
  /// restore may not have run yet, and between the question and the answer
  /// the queue can publish. Asking here means the test and the withdrawal
  /// happen in the same slot, after any pending restore.
  Future<PublicDirectoryStatus?> withdrawIfFolder(String folderId) =>
      _serial(() async {
        await _startLocked(republishOnStart: false);
        if (_status.folderId == folderId) return _withdrawLocked();
        if (_status.retiringFolderId == folderId) {
          final previous = _status;
          await _finishRetirementLocked();
          return previous;
        }
        return null;
      });

  Future<PublicDirectoryStatus> _withdrawLocked() async {
    final previous = _status;
    if (_closed || !previous.isPublished) return previous;
    if (!previous.withdrawalPending) {
      // Stop refreshing the pointer immediately, but do not revoke until
      // the intent is confirmed durable. An unconfirmed write must not
      // accidentally cause another republish.
      _setStatus(previous.pendingWithdrawal());
      _withdrawalIntentCommitted = false;
      _publicationIntentCommitted = false;
      _publicationSentAtMs = null;
      _lastPublished = null;
      _lifetimeDeferred = false;
      _timer?.cancel();
      _timer = null;
    }
    if (!_withdrawalIntentCommitted) {
      try {
        await _persistStatus(_status);
        _withdrawalIntentCommitted = true;
      } catch (error, stack) {
        _recordFailure('public-directory-withdraw-intent', error, stack);
        _armTimer();
        return previous;
      }
    }
    if ((previous.shareId == null && _revokeShare != null) ||
        (previous.shareId != null && !await _revoke(previous.shareId!))) {
      _armTimer();
      return previous;
    }
    final retiring = previous.retiringShareId;
    if (retiring != null &&
        retiring != previous.shareId &&
        !await _revoke(retiring)) {
      _armTimer();
      return previous;
    }
    // Revocation is idempotent. If clearing the intent fails, retain it
    // and never republish; the next retry can finish the same withdrawal.
    try {
      await _persistStatus(const PublicDirectoryStatus());
      _setStatus(const PublicDirectoryStatus());
      _withdrawalIntentCommitted = false;
      _timer?.cancel();
      _timer = null;
    } catch (error, stack) {
      _recordFailure('public-directory-withdraw-clear', error, stack);
      _armTimer();
    }
    return previous;
  }

  /// Re-list nothing here — just republish the CURRENT link with a fresh
  /// signature/lifetime so it survives the 2h cap. No-op when not published.
  Future<void> republishNow() {
    if (_closed || _publishPending != null) return Future.value();
    return _republishFlight ??= _serial(() async {
      final wasStarted = _started;
      await _startLocked();
      if (!wasStarted || _closed || !_status.isPublished) return;
      if (_status.withdrawalPending) {
        await _withdrawLocked();
      } else if (!await _checkOwnedLifetime()) {
        return;
      } else if (_status.publicationPending) {
        await _finishPublicationLocked();
      } else if (_status.cleanupPending) {
        await _finishRetirementLocked();
        final interval = _republishEvery;
        if (interval == null || !_publishedRecently(interval)) {
          await _republish();
        }
        _armTimer();
      } else {
        await _republish();
      }
    }).whenComplete(() => _republishFlight = null);
  }

  /// Resolve a nickname to its owner's published directory, or null if the
  /// name is unclaimed / has no live, valid directory record.
  Future<PublicDirectoryPointer?> resolveByNickname(String nickname) async {
    final owner = await _resolveNickname(nickname.trim());
    if (owner == null) return null;
    return resolveByNodeId(owner);
  }

  /// Resolve a known owner nodeId to their published directory.
  Future<PublicDirectoryPointer?> resolveByNodeId(NodeId owner) async {
    final List<Uint8List> records;
    try {
      records = await _transport.resolve(
        publicDirectoryRoute(owner),
        timeout: _resolveTimeout,
      );
    } catch (_) {
      return null;
    }
    final nowMs = _now().millisecondsSinceEpoch;
    PublicDirectoryPointer? best;
    for (final record in records) {
      final pointer = parsePublicDirectoryRecord(
        bytes: record,
        expectedOwner: owner,
        nowMs: nowMs,
        verify: _verify,
      );
      if (pointer == null || await _linkExpired(pointer.link)) continue;
      if (best == null || pointer.issuedAtUnixMs > best.issuedAtUnixMs) {
        best = pointer;
      }
    }
    return best;
  }

  Future<void> close() async {
    _closed = true;
    unawaited(_statusChanges.close());
    _timer?.cancel();
    _timer = null;
    // A barrier, not a flag: whatever is mid-flight finishes before the
    // caller may treat this service as gone.
    await _serial(() async {});
    await _publishPending
        ?.then<void>((_) {}, onError: (Object _, StackTrace _) {})
        .timeout(publishTimeout);
  }

  Future<void> _republish() async {
    if (_closed) return;
    final current = _status;
    if (!current.isPublished || current.withdrawalPending) return;
    if (current.publicationPending) return;
    if (!await _checkOwnedLifetime()) return;
    final refreshed = current.confirmedPublication(
      _now().millisecondsSinceEpoch,
    );
    if (await _publishRecord(refreshed)) {
      try {
        await _persistStatus(refreshed);
        _setStatus(refreshed);
      } catch (error, stack) {
        _recordFailure('public-directory-refresh-write', error, stack);
      }
    }
  }

  /// True when the capability is gone, or when there is nobody to ask.
  ///
  /// The "nobody to ask" case is deliberate: a directory wired without a
  /// revoker publishes pointers and never held the capability, so it has
  /// nothing to keep waiting for.
  Future<bool> _revoke(String shareId) async {
    final revoke = _revokeShare;
    if (revoke == null) return true;
    try {
      return await revoke(shareId);
    } catch (_) {
      return false;
    }
  }

  // Older saved pointers may contain a link whose format we cannot decode.
  // Such a link cannot establish an expiry; retain the previous retry
  // semantics, and never use its contents as evidence of revocation.
  Future<int?> _linkExpiry(String? link) async {
    if (link == null) return null;
    try {
      final parsed = await CloudCapabilityCodec.parseLink(link);
      return parsed is ParsedCloudFolderLink
          ? parsed.capability.expiresAtMs
          : null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _linkExpired(String? link) async {
    final expiry = await _linkExpiry(link);
    return expiry != null && expiry <= _now().millisecondsSinceEpoch;
  }

  bool _publishedRecently(Duration lifetime) {
    final previous = _lastPublished;
    if (previous == null) return false;
    final age = _elapsed() - previous.elapsed;
    if (age.isNegative || age >= lifetime) return false;
    // Local pacing uses elapsed time, but the signed carrier includes a
    // calendar validity window. On a clock correction the old publication
    // may no longer be usable, so do not treat it as a current publication.
    final wallAgeMs = _now().millisecondsSinceEpoch - previous.issuedMs;
    return wallAgeMs >= 0 &&
        wallAgeMs < lifetime.inMilliseconds &&
        (wallAgeMs - age.inMilliseconds).abs() <=
            const Duration(minutes: 1).inMilliseconds;
  }

  Future<HostedFolderLifetime> _readOwnedLifetime(String shareId, String link) {
    final active = _lifetimeRead;
    if (active != null) {
      if (active.shareId == shareId && active.link == link) {
        return active.result;
      }
      // A timeout does not cancel the owner's underlying storage work. Do
      // not queue more work behind a still-pending read, or reuse its result
      // for a replacement directory.
      return Future.error(StateError('directory lifetime read still pending'));
    }
    late final Future<HostedFolderLifetime> result;
    result =
        Future<HostedFolderLifetime>.sync(
          () => _localFolderLifetime!(shareId, link),
        ).whenComplete(() {
          if (identical(_lifetimeRead?.result, result)) _lifetimeRead = null;
        });
    _lifetimeRead = (shareId: shareId, link: link, result: result);
    return result;
  }

  /// The owned link still needs its original calendar gate. When the host
  /// has an unexpired local duration witness, a calendar refusal is a pause,
  /// not a command to create an irreversible tombstone. Explicit withdrawal
  /// does not pass through this method.
  Future<bool> _checkOwnedLifetime() async {
    final current = _status;
    final expiredByCalendar = await _linkExpired(current.link);
    final inspect = _localFolderLifetime;
    HostedFolderLifetime lifetime = HostedFolderLifetime.unknown;
    var unavailable = false;
    if (inspect != null && current.shareId != null && current.link != null) {
      try {
        lifetime = await _readOwnedLifetime(
          current.shareId!,
          current.link!,
        ).timeout(const Duration(seconds: 5));
      } catch (_) {
        unavailable = true;
      }
    }
    if (_closed) return false;
    if (lifetime == HostedFolderLifetime.ended ||
        (!unavailable &&
            expiredByCalendar &&
            lifetime == HostedFolderLifetime.unknown)) {
      _lifetimeDeferred = false;
      await _withdrawLocked();
      return false;
    }
    final deferred =
        unavailable ||
        lifetime == HostedFolderLifetime.calendarRefused ||
        (expiredByCalendar && lifetime == HostedFolderLifetime.live) ||
        (inspect != null && lifetime == HostedFolderLifetime.unknown);
    final changed = _lifetimeDeferred != deferred;
    _lifetimeDeferred = deferred;
    if (changed || deferred) _armTimer();
    return !deferred && !expiredByCalendar;
  }

  Future<bool> _publishRecord(PublicDirectoryStatus state) async {
    final link = state.link;
    if (link == null) return false;
    try {
      final linkExpiry = await _linkExpiry(link);
      final issued = _now().millisecondsSinceEpoch;
      final sentAt = _elapsed();
      final carrierExpiry =
          issued + kSpaceDiscoveryCarrierLifetime.inMilliseconds;
      final expiry = linkExpiry != null && linkExpiry < carrierExpiry
          ? linkExpiry
          : carrierExpiry;
      if (expiry <= issued || _closed) return false;
      final record = signPublicDirectoryRecord(
        owner: _selfId,
        ownerPublicKey: _selfPublicKey,
        title: state.title ?? '',
        link: link,
        issuedAtUnixMs: issued,
        expiresAtUnixMs: expiry,
        sign: _sign,
      );
      if (_publishPending != null) return false;
      late final Future<void> actual;
      actual = Future<void>.sync(() => _transport.publish(record)).whenComplete(
        () {
          if (identical(_publishPending, actual)) _publishPending = null;
        },
      );
      _publishPending = actual;
      await actual.timeout(publishTimeout);
      _lastPublished = (issuedMs: issued, elapsed: sentAt);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _recordFailure(String kind, Object error, StackTrace stack) {
    if (_closed) return;
    errorJournal.record(
      kind: kind,
      error: error,
      stack: stack,
      atMs: _now().millisecondsSinceEpoch,
    );
  }

  void _armTimer() {
    _timer?.cancel();
    _timer = null;
    final every = _republishEvery;
    if (every == null || _closed || !_status.isPublished) return;
    final interval =
        _status.withdrawalPending ||
            _status.publicationPending ||
            _status.cleanupPending ||
            _lifetimeDeferred
        ? const Duration(seconds: 30)
        : every;
    _timer = Timer.periodic(interval, (_) {
      unawaited(
        republishNow().then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) =>
              _recordFailure('public-directory-timer', error, stack),
        ),
      );
    });
  }

  Future<void> _persistStatus(PublicDirectoryStatus status) async {
    final value = jsonEncode(status.toJson());
    try {
      await _putSetting(_settingKey, value);
    } catch (error, stack) {
      try {
        if (await _getSetting(
              _settingKey,
            ).timeout(const Duration(seconds: 5)) ==
            value) {
          return;
        }
      } catch (_) {}
      Error.throwWithStackTrace(error, stack);
    }
  }
}
