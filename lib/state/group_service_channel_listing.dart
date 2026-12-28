part of 'group_service.dart';

/// Consent belongs to the owner on this device. Do not copy a channel's
/// name into settings, or let a subsequent rename publish a new name.
extension SpaceChannelListing on GroupService {
  String _listingKey(NodeId id) => 'space.channelListing.v1.${id.hex}';

  String _approval(SpaceChannel channel) => crypto.sha256
      .convert(
        utf8.encode(
          jsonEncode([
            selfId.hex,
            channel.spaceId.hex,
            channel.channelId.hex,
            channel.createdAtMs,
            channel.name,
          ]),
        ),
      )
      .toString();

  Future<bool> canListChannelNames(NodeId id) async =>
      await _eligibleChannels(id) != null;

  Future<List<SpaceChannel>?> _eligibleChannels(NodeId id) async {
    final bundle = await load(id);
    if (bundle == null ||
        !bundle.manifest.isSpace ||
        bundle.manifest.visibility != SpaceVisibility.public ||
        bundle.manifest.discoverable != true) {
      return null;
    }
    final state = _stateOfBundle(bundle);
    if (!state.isActive || state.roleOf(selfId) != GroupRole.owner) return null;
    // Only the ordinary, signed control log. Never enumerate protected rows.
    return [
      for (final c in state.channels.values)
        if (!c.archived &&
            c.access == SpaceChannelAccess.space &&
            c.kind == SpaceChannelKind.text &&
            !RegExp(r'[\x00-\x1f\x7f]').hasMatch(c.name) &&
            spaceDiscoveryPublishedSearchTerms(c.name).isNotEmpty)
          c,
    ];
  }

  Future<Set<String>> _approved(NodeId id) async {
    final value = await _storage.getSetting(_listingKey(id));
    if (value == null || value.isEmpty) return {};
    return value
        .split(',')
        .take(SpacePublicDiscoveryPayload.maxChannels)
        .toSet();
  }

  /// Null means the current channel cannot be listed by this identity.
  Future<bool?> channelSearchListing(SpaceChannel channel) async {
    final eligible = await _eligibleChannels(channel.spaceId);
    final token = _approval(channel);
    if (eligible == null || !eligible.any((c) => _approval(c) == token)) {
      return null;
    }
    return (await _approved(channel.spaceId)).contains(token);
  }

  Future<bool> setChannelSearchListing(SpaceChannel channel, bool enabled) =>
      _serialized(channel.spaceId, () async {
        final id = channel.spaceId;
        final eligible = await _eligibleChannels(id);
        final token = _approval(channel);
        if (eligible == null) return false;
        final valid = eligible.map(_approval).toSet();
        if (!valid.contains(token)) return false;
        final approved = (await _approved(id)).intersection(valid);
        if (enabled) {
          approved.add(token);
        } else {
          approved.remove(token);
        }
        if (approved.length > SpacePublicDiscoveryPayload.maxChannels) {
          return false;
        }
        final value = approved.join(',');
        await _storage.putSetting(_listingKey(id), value);
        if ((await _storage.getSetting(_listingKey(id)) ?? '') != value) {
          return false;
        }
        _spaceListingRevision++;
        _publishedPublicSpaceDescriptors.remove(id.hex);
        if (!_disposed) changes.value++;
        return true;
      });

  String _listingCacheKey(NodeId id) => 'space.channelRelay.v1.${id.hex}';

  SpaceDiscoveryCarrierRoute _listingRoute(NodeId id) =>
      SpaceDiscoveryCarrierRoute.search(
        spaceDiscoverySearchTokenHash('channel-list:${id.hex}'),
      );

  Future<SpacePublicDiscoveryPayload?> _channelListing(
    SpacePublicDiscoveryPayload base,
  ) async {
    final descriptor = base.descriptor;
    final id = descriptor.spaceId;
    final key = _listingCacheKey(id);
    final stored = await _storage.getSetting(key);
    SpacePublicDiscoveryPayload? best;
    // Retain only public metadata. Never persist an old holder's availability
    // or use another node's key to sign the new carrier.
    final envelope = base.toJson();
    void consider(Map data) {
      final candidate = SpacePublicDiscoveryPayload.fromJson({
        ...data,
        ...envelope,
        'v': 3,
      });
      if (candidate == null ||
          !candidate.verifyAt(_now(), _signer.verifyDetached)) {
        return;
      }
      final stamp = candidate.channelIssuedAtMs!;
      if (best == null ||
          stamp > best!.channelIssuedAtMs! ||
          (stamp == best!.channelIssuedAtMs &&
              candidate.channelNames.isEmpty)) {
        best = candidate;
      }
    }

    if (stored != null && stored.isNotEmpty) {
      try {
        final data = jsonDecode(stored);
        if (data is Map) consider(data);
      } on FormatException {
        // A corrupt cache never authorizes a listing.
      }
    }
    if (descriptor.publisher == selfId) {
      final approved = await _approved(id);
      final names = {
        for (final c in await _eligibleChannels(id) ?? <SpaceChannel>[])
          if (approved.contains(_approval(c))) c.name,
      }.toList()..sort();
      if (names.isEmpty && best == null) return null;
      final issued = max(_now(), (best?.channelIssuedAtMs ?? 0) + 1);
      final unsigned = SpacePublicDiscoveryPayload(
        descriptor: descriptor,
        holder: base.holder,
        channelNames: names,
        channelIssuedAtMs: issued,
      );
      best = null;
      consider({
        'names': names,
        'namesIssuedAt': issued,
        'namesSignature': base64Encode(
          _signer.signDetached(unsigned.channelBytes()).signature,
        ),
      });
      if (best == null) throw StateError('Cannot sign channel listing');
    } else {
      final rows = await _resolvePublicDiscoveryRoute(
        _listingRoute(id),
        timeout: const Duration(seconds: 2),
      );
      for (final row in rows) {
        if (row.channelIssuedAtMs != null &&
            row.descriptor.descriptorHash == descriptor.descriptorHash) {
          consider(row.toJson());
        }
      }
    }
    final listing = best;
    if (listing == null) return null;
    if (listing.toBytes().length > kSpaceDiscoveryCarrierPayloadMaxBytes) {
      throw StateError('Channel listing too large');
    }
    final encoded = jsonEncode({
      'names': listing.channelNames,
      'namesIssuedAt': listing.channelIssuedAtMs,
      'namesSignature': base64Encode(listing.channelSignature!),
    });
    if (encoded != stored) await _storage.putSetting(key, encoded);
    return listing;
  }
}
