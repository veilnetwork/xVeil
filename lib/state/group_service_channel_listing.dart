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

  Future<SpacePublicDiscoveryPayload?> _channelListing(
    SpacePublicDiscoveryPayload base,
  ) async {
    final id = base.descriptor.spaceId;
    if (base.descriptor.publisher != selfId) return null;
    final approved = await _approved(id);
    if (approved.isEmpty) return null;
    final names = {
      for (final c in await _eligibleChannels(id) ?? <SpaceChannel>[])
        if (approved.contains(_approval(c))) c.name,
    }.toList()..sort();
    if (names.isEmpty) return null;
    final unsigned = SpacePublicDiscoveryPayload(
      descriptor: base.descriptor,
      holder: base.holder,
      channelNames: names,
    );
    final signed = SpacePublicDiscoveryPayload(
      descriptor: base.descriptor,
      holder: base.holder,
      channelNames: names,
      channelSignature: _signer.signDetached(unsigned.channelBytes()).signature,
    );
    if (!signed.verifyAt(_now(), _signer.verifyDetached) ||
        signed.toBytes().length > kSpaceDiscoveryCarrierPayloadMaxBytes) {
      throw StateError('Cannot publish the signed channel listing');
    }
    return signed;
  }
}
