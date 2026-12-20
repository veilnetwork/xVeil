import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import '../core/bounded_file.dart';
import 'file_export.dart';
import 'file_names.dart';

/// Export only the certificate. Its independent recovery code stays separate.
/// Returns false when the person cancels the system save dialog.
Future<bool> saveRecoveryCertificateToFile(
  String certificate,
  String suggestedName,
) async {
  final bytes = Uint8List.fromList(utf8.encode(certificate));
  if (defaultTargetPlatform == TargetPlatform.macOS) {
    // Use the directory chooser instead of the save sheet. A directory grant
    // also lets us publish the complete file without replacing an older copy.
    if (!RegExp(r'^[a-zA-Z0-9_-]+[.]xvrc$').hasMatch(suggestedName)) {
      throw ArgumentError('Invalid recovery certificate file name');
    }
    final directory = await FilePicker.getDirectoryPath();
    if (directory == null) return false;
    if (!Directory(directory).isAbsolute) {
      throw StateError('Expected an absolute export directory');
    }
    final file = File(uncontestedPath(directory, suggestedName));
    final saved = await writeStreamedFile(
      file: file,
      size: bytes.length,
      read: (offset, want) async =>
          Uint8List.sublistView(bytes, offset, offset + want),
      replaceExisting: false,
    );
    if (!saved) throw StateError('Could not publish the certificate');
    await _verifyCertificate(file, bytes);
    return true;
  }
  // file_picker 11 writes these bytes on every platform. Android/iOS require
  // them before opening the picker; a path-only request throws without a UI.
  final destination = await FilePicker.saveFile(
    fileName: suggestedName,
    bytes: bytes,
  );
  if (destination == null) return false;

  // Mobile exports go through document providers. In particular, Android
  // returns a provider URI's path, NOT a path dart:io can reopen. The native
  // picker completes after exporting, or reports an error/cancellation.
  final platform = defaultTargetPlatform;
  if (platform != TargetPlatform.android && platform != TargetPlatform.iOS) {
    await _verifyCertificate(File(destination), bytes);
  }
  return true;
}

Future<void> _verifyCertificate(File file, Uint8List bytes) async {
  final wrote = await readFileBytesBounded(file, maxBytes: bytes.length);
  if (!listEquals(wrote, bytes)) {
    throw StateError('the certificate did not read back as written');
  }
}
