part of 'messaging_core.dart';

/// Membership-authorized registration and serving scope for group content.
/// The main service retains transport and storage primitives while this object
/// owns the short-lived grant maps and their public registration workflow.
class _MessagingGroupContent {
  _MessagingGroupContent(this._owner);

  final MessagingService _owner;

  // All three maps are process-local leases in the same elapsed retry clock.
  // The group layer separately checks the signed request's calendar validity.
  int get _leaseNowMs => _owner._retryNow().millisecondsSinceEpoch;

  /// Keep independent leases for files shared in multiple groups.
  /// Granted by the group layer after [onGroupContentRequest] authorizes; lets
  /// [_serveStream] serve a NON-contact group member. RAM-only — after a
  /// restart the member's retry re-authorizes.
  final Map<(NodeId, String), Map<NodeId?, int>> _groupServeGrants = {};

  /// Receiver-side mirror of the group content authorization: these peers are
  /// current group members that the group layer has just sent a signed fetch
  /// request for THIS cid. It only permits us to attempt a stream; the holder
  /// still independently verifies membership+reference and silently denies the
  /// stream unless [_groupServeGrants] contains the matching requester/cid.
  final Map<String, int> _groupPullSources = {};

  /// Public-feed capability pulls share the content-addressed transport but
  /// never mint membership receipts. Keep their admission scope separate so a
  /// verified public download cannot be misreported as group distribution.
  final Map<String, int> _publicPullSources = {};

  void clear() {
    _groupServeGrants.clear();
    _groupPullSources.clear();
    _publicPullSources.clear();
  }

  /// Persist and send a signed group content-fetch request without opening a
  /// general stranger-send capability. The group binding in [frameId] lets the
  /// durable outbox re-drive this exact request to a co-member.
  Future<void> sendGroupContentRequest(NodeId dst, String requestJson) async {
    GroupContentRequest? request;
    try {
      request = GroupContentRequest.fromJson(jsonDecode(requestJson));
    } catch (_) {
      // Malformed local request: do not enqueue it.
    }
    if (request == null) return;

    // Authorize the reply path before the request leaves this process. A
    // verified holder answers with a live manifest/ref advertisement; without
    // this receiver-side scope the normal contact gate would drop it before
    // the delayed group pull starts. The holder still verifies membership,
    // the group reference and freshness independently.
    allowGroupPullSources(request.contentId, [dst]);
    // The destination belongs in the id: the same request goes to every holder
    // we ask, and the durable outbox is keyed by frameId — `enqueueOutboxFrame`
    // returns early on a key it already has, so the second holder's frame was
    // silently dropped and never sent (audit XV-02).
    final frameId =
        'gcr:${request.groupId.hex}:${request.contentId}:${request.nonce}'
        ':${dst.hex}';
    final wire = WireEnvelope.groupContentRequest(
      requestJson,
    ).withFrameId(frameId).encode();
    await _owner._outbox.enqueue(dst, frameId, wire);
    unawaited(() async {
      try {
        await _owner._send(dst, wire);
      } catch (_) {
        // The local outbox re-drives this request while it is fresh.
      }
    }());
  }

  Future<void> lookupHolder(
    NostrChatRoute route,
    NodeId peer,
    WireEnvelope envelope,
  ) async {
    final id = envelope.frameId;
    if (id == null || _owner._anonymous) return;
    final request = GroupContentRequest.fromJson(jsonDecode(envelope.body));
    if (request == null || request.requester != route.me) return;
    final cid = request.contentId;
    final key = _MessagingOutbox._key(peer.hex, id);
    final consent = _owner._realtimeControl;
    final epoch = consent._consentEpoch(peer);
    bool pending() =>
        consent._consentCurrent(peer, epoch) &&
        identical(_owner.nostrRouteFor?.call(peer), route) &&
        _owner._outbox._pendingKeys.contains(key) &&
        !_owner._cancelledDownloads.contains(cid) &&
        (_groupPullSources['${peer.hex}|$cid'] ?? 0) > _leaseNowMs &&
        _owner.routeFor?.call(peer) == null;
    await route.lookupGroupContentEndpoints(
      (message) => _owner.deliverInbound(message, waitForReceipts: false),
      frameId: id,
      pending: pending,
      allowStream: () => _owner._p2pStreamAllowed(peer),
    );
  }

  /// Send a completion receipt over the live authenticated transport only.
  ///
  /// Unlike the request this is intentionally never put in the outbox or
  /// mailbox: it is bounded by the holder's in-RAM request challenge and is
  /// diagnostics/proof material, not a user-visible or durable read event.
  Future<void> sendGroupContentReceipt(NodeId dst, String receiptJson) =>
      _owner._send(dst, WireEnvelope.groupContentReceipt(receiptJson).encode());

  /// Allow [peer] to pull [cid] for [ttl] (defaults to the request window).
  void grantGroupContentServe(
    NodeId peer,
    String cid, {
    Duration ttl = const Duration(minutes: 10),
    NodeId? groupId,
  }) {
    final now = _leaseNowMs;
    _groupServeGrants.removeWhere((_, leases) {
      leases.removeWhere((_, exp) => exp <= now);
      return leases.isEmpty;
    });
    (_groupServeGrants[(peer, cid)] ??= {})[groupId] = now + ttl.inMilliseconds;
    devLog(
      () =>
          'xVeil[content]: group serve GRANTED '
          '${cid.substring(0, cid.length < 12 ? cid.length : 12)} '
          '-> ${peer.short}',
    );
    // A successful signed membership check is also a safe, live holder
    // announcement. Send it only when we really have the verified blob; a
    // non-holder remains completely silent, preserving the no-read-oracle
    // contract. This avoids blind stream opens to every group member (and the
    // native timeout of each offline member) before the requester reaches the
    // one member that downloaded the content.
    unawaited(advertiseGrantedGroupContent(peer, cid));
  }

  Future<void> advertiseGrantedGroupContent(NodeId peer, String cid) async {
    if (!await _owner._storage.hasFile(cid)) return;
    final manifest =
        _owner._serving[cid]?.manifest ??
        await _owner._loadPersistedManifest(cid);
    if (manifest == null ||
        manifest.contentId != cid ||
        !groupServeGranted(peer, cid)) {
      return;
    }
    try {
      await _owner._sendGroupContentManifest(
        peer,
        _owner._baseContentManifest(manifest),
      );
      devLog(
        () =>
            'xVeil[content]: group holder announced '
            '${cid.substring(0, cid.length < 12 ? cid.length : 12)} '
            '-> ${peer.short}',
      );
    } catch (e) {
      // Best-effort live hint. The signed request remains durable and the
      // requester retains the blind, content-addressed stream fallback.
      devLog(
        () =>
            'xVeil[content]: group holder announcement failed '
            '${cid.substring(0, cid.length < 12 ? cid.length : 12)} '
            '-> ${peer.short}: $e',
      );
    }
  }

  void retainGroupContentGrants(NodeId groupId, bool Function(NodeId) keep) {
    _groupServeGrants.removeWhere((key, leases) {
      if (leases.containsKey(groupId) && !keep(key.$1)) leases.remove(groupId);
      return leases.isEmpty;
    });
  }

  bool groupServeGranted(NodeId peer, String cid) =>
      _groupServeGrants[(peer, cid)]?.values.any(
        (expiry) => expiry > _leaseNowMs,
      ) ??
      false;

  void allowGroupPullSources(
    String cid,
    Iterable<NodeId> peers, {
    Duration ttl = const Duration(minutes: 10),
  }) {
    final now = _leaseNowMs;
    _groupPullSources.removeWhere((_, exp) => exp <= now);
    final expires = now + ttl.inMilliseconds;
    for (final peer in peers) {
      _groupPullSources['${peer.hex}|$cid'] = expires;
    }
  }

  bool groupPullSourceAllowed(NodeId peer, String cid) {
    final now = _leaseNowMs;
    final key = '${peer.hex}|$cid';
    return (_groupPullSources[key] ?? 0) > now ||
        (_publicPullSources[key] ?? 0) > now;
  }

  void allowPublicPullSources(
    String cid,
    Iterable<NodeId> peers, {
    required Duration ttl,
  }) {
    final now = _leaseNowMs;
    _publicPullSources.removeWhere((_, exp) => exp <= now);
    final expires = now + ttl.inMilliseconds;
    for (final peer in peers) {
      _publicPullSources['${peer.hex}|$cid'] = expires;
    }
  }

  void clearGroupPullSources(String cid) {
    _groupPullSources.removeWhere((key, _) => key.endsWith('|$cid'));
    _publicPullSources.removeWhere((key, _) => key.endsWith('|$cid'));
  }

  /// Report only sources that were explicitly authorized for this group pull.
  /// Callers invoke this after the complete blob is hash-verified and durable.
  Future<void> reportVerifiedSources(
    String cid,
    Iterable<NodeId> sources,
  ) async {
    final verified = <String, NodeId>{};
    final now = _leaseNowMs;
    for (final source in sources) {
      if ((_groupPullSources['${source.hex}|$cid'] ?? 0) > now) {
        verified[source.hex] = source;
      }
    }
    if (verified.isEmpty) return;
    final callback = _owner.onGroupContentVerifiedSources;
    if (callback == null) return;
    try {
      await callback(cid, Set<NodeId>.unmodifiable(verified.values));
    } catch (e) {
      // The bytes are already verified and persisted. A best-effort
      // observability receipt must never turn that success into a failed
      // download.
      devLog(
        () =>
            'xVeil[content]: verified-source receipt failed '
            '${cid.substring(0, cid.length < 12 ? cid.length : 12)}: $e',
      );
    }
  }

  // Keep the scope on disk even when a replica restarts without a live
  // group service. The same bytes can also have an independent private offer.
  Future<void> markGroupContent(String cid) async {
    final key = 'group-content:$cid';
    if (await _owner._storage.getSetting(key) == null) {
      await _owner._storage.putSetting(key, '1');
    }
  }

  // A bare offer has no message row. Bind it to the intended recipient
  // so another contact cannot reuse it after a restart.
  Future<void> recordBareOffer(NodeId peer, String cid) =>
      _owner._storage.putSetting('bare-offer:${peer.hex}:$cid', '1');

  Future<void> recordPrivateSource(
    NodeId peer,
    String cid, {
    required bool stored,
  }) async {
    // The live group pull lease can expire while a long download finishes.
    if (await _owner._storage.getSetting('group-content:$cid') != null) return;
    if (stored) {
      // Only a verified private replica in the encrypted store can seed
      // the contact swarm. Never extend this to a saved filesystem path.
      await _owner._storage.putSetting('contact-replica:$cid', '1');
    } else {
      await recordBareOffer(peer, cid);
    }
  }

  Future<bool> hasBareOffer(NodeId peer, String cid) async {
    final store = _owner._storage;
    if (await store.getSetting('bare-offer:${peer.hex}:$cid') == '1') {
      return true;
    }
    return await store.getSetting('contact-replica:$cid') == '1' &&
        await store.hasFile(cid) &&
        await store.getSetting('group-content:$cid') == null;
  }

  Future<bool> requiresGrant(NodeId peer, String cid) async {
    if (await hasBareOffer(peer, cid)) return false;
    // Legacy profiles have no group-content marker. Only a separate
    // eligible offer to this recipient can replace a membership grant.
    final rows = await _owner._storage.loadMessages(peer.hex);
    for (final row in rows.reversed) {
      if (row.direction != MessageDirection.outgoing ||
          (row.fileContentId ?? row.fileId) != cid) {
        continue;
      }
      final offer = _StoredPostEligibility(_owner, peer, row);
      await offer.prepare();
      if (offer.canSend) return false;
    }
    return true;
  }

  Future<void> persistRequiredGroupManifest(ContentManifest manifest) async {
    final cid = manifest.contentId;
    // The manifest is what makes the blob/source SERVABLE — a swallowed failure
    // here mints a ref nobody can fetch. Retry the transient first-write failure
    // once, then make the caller refuse to post the group reference.
    final mfBytes = Uint8List.fromList(
      utf8.encode(jsonEncode(manifest.toJson())),
    );
    try {
      await _owner._storage.storeFile('mf:$cid', mfBytes, name: 'manifest');
    } catch (e) {
      devLog(() => 'xVeil[content]: group manifest persist retry after: $e');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      await _owner._storage.storeFile('mf:$cid', mfBytes, name: 'manifest');
    }
  }

  /// Register in-RAM [bytes] as fetchable group content: the blob goes into
  /// the encrypted file store under its contentId and the manifest under
  /// `mf:<cid>`, so [_serveStream] can serve it to membership-granted members.
  /// Idempotent — the cid is content-derived. Returns the contentId the signed
  /// group message should carry.
  Future<String> registerGroupContent(
    Uint8List bytes, {
    required String name,
  }) async {
    // Match streamed offers. The legacy 256-byte fallback would enqueue
    // sixteen times as many relay sends ahead of interactive traffic.
    final m = ContentManifest.fromBytes(
      name,
      bytes,
      chunkBytes: MessagingService._contentChunkBytes,
    );
    final cid = m.contentId;
    await markGroupContent(cid);
    if (!await _owner._storage.hasFile(cid)) {
      await _owner._storage.storeFile(cid, bytes, name: name);
    }
    await persistRequiredGroupManifest(m);
    final previous = _owner._serving[cid];
    if (previous?.source != null) {
      _owner._retireServeSourceForContent(cid, previous!.source!);
    }
    _owner._serving[cid] = (
      manifest: m,
      source: null,
      sourceRecord: null,
      servedAt: _owner._retryNow(),
    );
    _owner._evictServing();
    _owner._ensureContentTimer();
    devLog(
      () =>
          'xVeil[content]: group content registered '
          '${cid.substring(0, 12)} (${bytes.length}B)',
    );
    return cid;
  }

  /// Register arbitrarily large group content directly from the user's source
  /// file. Hashing and later serving are range-based, so RAM is bounded by one
  /// adaptive piece and the cleartext is never copied to a staging file or the
  /// hidden volume. [close] ownership transfers to this service on entry.
  ///
  /// When [sourcePath] is present, the source and hashing parameters are also
  /// recorded so a restart can reopen/revalidate it for a later group pull.
  ///
  /// [sourceRoots] are the folders that AUTHORIZED this registration — an API
  /// token's `fileRoots`. Their presence is what marks the durable record as
  /// delegated rather than user-picked, and they are what a reopen hours later
  /// re-checks against the grants that exist THEN. The 1:1 send has recorded
  /// them since `5e78b5c`; the group path did not, so every group offer looked
  /// like a person picking a file here and outlived both the folder leaving
  /// the token and the token being revoked (audit XV-04). Empty stays empty:
  /// a file a person chose in this app is gated by nothing, and must not
  /// become gated by fixing this.
  Future<String> registerGroupContentStreaming(
    String name,
    int size,
    Future<Uint8List> Function(int offset, int length) read, {
    required Future<void> Function() close,
    String? sourcePath,
    List<String> sourceRoots = const [],
  }) async {
    if (size <= 0) {
      await close();
      throw ArgumentError.value(size, 'size', 'must be positive');
    }
    if (sourcePath == null && sourceRoots.isNotEmpty) {
      await close();
      throw ArgumentError('delegated source requires a path');
    }
    final _ServedRecord? sourceRecord = sourcePath == null
        ? null
        : (
            path: sourcePath,
            size: size,
            pieceSize: MessagingService.adaptivePieceSize(size),
            name: name,
            roots: List<String>.unmodifiable(sourceRoots),
          );
    final source = (read: read, close: close);
    final ContentManifest manifest;
    try {
      manifest = await ContentManifest.fromReader(
        name: name,
        size: size,
        pieceSize: MessagingService.adaptivePieceSize(size),
        chunkBytes: MessagingService._contentChunkBytes,
        readRange: read,
      );
      if (sourceRecord != null &&
          !await _owner._servedSourceStillAuthorized(
            manifest.contentId,
            sourceRecord,
          )) {
        throw _SourceAccessRevoked();
      }
      await markGroupContent(manifest.contentId);
      await persistRequiredGroupManifest(manifest);
    } catch (_) {
      await close();
      rethrow;
    }
    final cid = manifest.contentId;
    if (sourcePath != null) {
      try {
        await _owner._storage.putSetting(
          'served:$cid',
          jsonEncode({
            'path': sourcePath,
            'size': size,
            'pieceSize': manifest.pieceSize,
            'name': name,
            // The grant this offer was made under. Recorded so a later reopen
            // can ask whether it still holds instead of assuming it does.
            if (sourceRecord!.roots.isNotEmpty) 'roots': sourceRecord.roots,
          }),
        );
      } catch (e) {
        // The live source remains valid. This only loses restart durability.
        devLog(
          () =>
              'xVeil[content]: group durable source persist failed for '
              '${cid.substring(0, 12)}: $e',
        );
      }
    }

    final previous = _owner._serving[cid];
    final activePrevious = (_owner._activeStreamServes[cid] ?? 0) > 0
        ? previous?.source
        : null;
    if (activePrevious != null) {
      // Same bytes are already flowing from another handle. Keep that source
      // stable and release the newly-hashed duplicate.
      await close();
      _owner._serving[cid] = (
        manifest: manifest,
        source: activePrevious,
        sourceRecord: previous?.sourceRecord,
        servedAt: _owner._retryNow(),
      );
    } else {
      if (previous?.source != null &&
          !_owner._sameServeSource(previous!.source!, source)) {
        _owner._retireServeSourceForContent(cid, previous.source!);
      }
      _owner._serving[cid] = (
        manifest: manifest,
        source: source,
        sourceRecord: sourceRecord,
        servedAt: _owner._retryNow(),
      );
    }
    _owner._evictServing();
    _owner._ensureContentTimer();
    devLog(
      () =>
          'xVeil[content]: group source registered '
          '${cid.substring(0, 12)} (${manifest.pieceCount} pieces, ${size}B)',
    );
    return cid;
  }

  /// Returns the original user-selected source path only after re-hashing it
  /// against [cid]. A moved or modified plaintext source is never opened under
  /// an old signed media reference.
  ///
  /// Shares the serve path's checks and its verdict cache, so the two cannot
  /// drift into disagreeing about the same file (audit X-02). Handing the
  /// plaintext path out IS an open, so the grant is re-checked here for the
  /// same reason it is on the serve path.
  Future<String?> verifiedSourcePath(String cid) async {
    final record = _owner._parseServedRecord(
      await _owner._storage.getSetting('served:$cid'),
    );
    if (record == null) return null;
    if (!await _owner._servedSourceStillAuthorized(cid, record)) return null;
    return await _owner._servedSourceStillMatches(cid, record)
        ? record.path
        : null;
  }

  /// The active (unexpired) grants, for the debug hook / tests.
  List<Map<String, Object>> debugGroupServeGrants() {
    final now = _leaseNowMs;
    return [
      for (final e in _groupServeGrants.entries)
        for (final expiry in e.value.values)
          if (expiry > now)
            {
              'peer': e.key.$1.hex,
              'cid': e.key.$2,
              'expiresInMs': expiry - now,
            },
    ];
  }
}
