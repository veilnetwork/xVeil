import 'dart:convert';

import 'toml_string.dart';

const configuredPublicationTime = String.fromEnvironment(
  'XVEIL_PUBLICATION_TIME',
);

class PublicationTimeUnavailable implements Exception {
  const PublicationTimeUnavailable();
}

/// Pass the same deployment pins to native admission and device renewal.
String withPublicationTime(String toml, String configuration) {
  if (configuration.isEmpty) return toml;
  final config = jsonDecode(configuration) as Map<String, dynamic>;
  final scope = tomlBasicString(config['scope'] as String);
  final witnesses = (config['witnesses'] as List<dynamic>)
      .cast<Map<String, dynamic>>();
  final result = StringBuffer(toml)
    ..writeln()
    ..writeln('[publication_time]')
    ..writeln('scope = $scope');
  for (final witness in witnesses) {
    final address = tomlBasicString(witness['address'] as String);
    final key = tomlBasicString(witness['public_key'] as String);
    result
      ..writeln('[[publication_time.witnesses]]')
      ..writeln('address = $address')
      ..writeln('public_key = $key');
  }
  return result.toString();
}
