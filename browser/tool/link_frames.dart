// Feed the browser tests exactly the same URI frames as the native dialog.
import 'dart:convert';
import 'dart:io';

// The browser fixture imports the native encoder without a Flutter app dependency.
// ignore: avoid_relative_lib_imports
import '../../lib/core/browser_link_qr.dart';

Future<void> main() async {
  stdout.write(
    jsonEncode(browserLinkFrames(await stdin.transform(utf8.decoder).join())),
  );
}
