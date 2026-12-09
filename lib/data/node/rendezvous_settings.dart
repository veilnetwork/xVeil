import 'dart:convert';

import '../storage/storage.dart';
import 'network_flavor.dart';
import 'toml_string.dart';

const kRendezvousSettingKey = 'network.rendezvous.v1';

String get defaultRendezvousNetwork =>
    veilNetwork == VeilNetwork.testnet ? 'testnet' : 'production';

/// Public discovery settings, not network authentication. Store the pair as
/// one record so a partial save cannot mix two different meeting points.
class RendezvousSettings {
  const RendezvousSettings({this.name = '', this.key = ''});

  final String name;
  final String key;

  bool get isDefault => name.isEmpty && key.isEmpty;
  String get effectiveName => name.isEmpty ? defaultRendezvousNetwork : name;

  bool get validName {
    if (name.isEmpty) return true;
    final match = RegExp(r'[a-z][a-z0-9-]{0,63}').matchAsPrefix(name);
    if (match?.end != name.length || name.endsWith('-')) {
      return false;
    }
    return !const ['production', 'testnet'].contains(name) ||
        name == defaultRendezvousNetwork;
  }

  bool get validKey => utf8.encode(key).length <= 256;
  bool get isValid => validName && validKey;

  String encode() => jsonEncode({'name': name, 'key': key});

  static RendezvousSettings? decode(String raw) {
    try {
      final value = jsonDecode(raw);
      if (value is! Map ||
          value['name'] is! String ||
          value['key'] is! String) {
        return null;
      }
      final settings = RendezvousSettings(
        name: value['name'] as String,
        key: value['key'] as String,
      );
      return settings.isValid ? settings : null;
    } catch (_) {
      return null;
    }
  }

  /// Compose a new TOML section. Empty is the native migration default.
  String applyToToml(String toml) {
    if (!isValid) throw ArgumentError('Invalid discovery settings');
    if (isDefault) return toml;
    return '$toml\n[rendezvous]\n'
        '${name.isEmpty ? '' : 'name = ${tomlBasicString(name)}\n'}'
        'key = ${tomlBasicString(key)}\n'
        'legacy = false\n';
  }
}

/// Null means the space could not be read, never permission to use the common
/// public point. An absent record means untouched defaults.
Future<RendezvousSettings?> rendezvousSettingsInSpace(Storage storage) async {
  if (!storage.isOpen) return null;
  try {
    final raw = await storage.getSetting(kRendezvousSettingKey);
    return raw == null
        ? const RendezvousSettings()
        : RendezvousSettings.decode(raw);
  } catch (_) {
    return null;
  }
}

Future<bool> setRendezvousSettingsInSpace(
  Storage storage,
  RendezvousSettings settings,
) async {
  if (!storage.isOpen || !settings.isValid) return false;
  try {
    await storage.putSetting(kRendezvousSettingKey, settings.encode());
    return true;
  } catch (_) {
    return false;
  }
}

/// On a read fault, preserve existing opt-outs and never widen to public
/// discovery even if a previously configured key is no longer readable.
List<String>? rendezvousMeetingPoints(
  List<String>? points,
  RendezvousSettings? settings,
) => settings != null
    ? points
    : (points ?? const ['local_network'])
          .where((point) => point == 'local_network')
          .toList();
