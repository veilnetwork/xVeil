import 'dart:io';

import '../storage/storage.dart';

/// Operator hints are scoped separately from verified Mainline respondents.
/// No DNS or socket access while editing or composing the config.
class MainlineSeeds {
  static String _key(String scope) => 'node.mainline.seeds.v1.$scope';

  static List<String> parse(String text) {
    const invalid = FormatException('Invalid Mainline UDP endpoint');
    if (text.length > 512) throw invalid;
    final result = <String>[];
    final seen = <String>{};
    for (final line in text.split('\n')) {
      final value = line.trim();
      if (value.isEmpty) continue;
      final match = RegExp(
        r'^(?:([0-9.]+)|\[([a-fA-F0-9:]+)\]):([0-9]{1,5})$',
      ).firstMatch(value);
      if (match == null || result.length == 3) throw invalid;
      final addr = InternetAddress.tryParse(match[1] ?? match[2]!);
      final port = int.parse(match[3]!);
      if (addr == null || port == 0 || port > 65535) throw invalid;
      final b = addr.rawAddress;
      if (b.length == 4) {
        if (match[1] != b.join('.') ||
            b[0] == 0 ||
            b[0] == 10 ||
            b[0] == 127 ||
            b[0] >= 224 ||
            b[0] == 100 && b[1] >= 64 && b[1] <= 127 ||
            b[0] == 169 && b[1] == 254 ||
            b[0] == 172 && b[1] >= 16 && b[1] <= 31 ||
            b[0] == 192 && b[1] == 168) {
          throw invalid;
        }
      } else if (match[2] == null || (b.first & 0xe0) != 0x20) {
        // Global unicast only. Excludes scoped and mapped addresses.
        throw invalid;
      }
      if (!seen.add(b.join('.'))) throw invalid;
      result.add(
        b.length == 4 ? '${addr.address}:$port' : '[${addr.address}]:$port',
      );
    }
    return result;
  }

  static Future<List<String>> read(Storage storage, String scope) async =>
      parse(await storage.getSetting(_key(scope)) ?? '');

  static Future<void> save(Storage storage, String scope, String text) =>
      storage.putSetting(_key(scope), parse(text).join('\n'));

  static Future<String> compose(
    String toml,
    Storage storage,
    String scope,
  ) async {
    try {
      final seeds = await read(storage, scope);
      if (seeds.isEmpty) return toml;
      final line = 'mainline_seeds = [${seeds.map((s) => '"$s"').join(', ')}]';
      final existing = RegExp(
        r'^[ \t]*mainline_seeds[ \t]*=.*$',
        multiLine: true,
      );
      if (existing.hasMatch(toml)) return toml.replaceFirst(existing, line);
      const marker = '[global]\n';
      return toml.contains(marker)
          ? toml.replaceFirst(marker, '$marker$line\n')
          : '$toml\n[global]\n$line\n';
    } catch (_) {
      // Invalid or unreadable optional hints must not prevent startup.
      return toml;
    }
  }
}
