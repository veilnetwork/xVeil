import 'package:flutter/services.dart' show MethodChannel;

Future<String?> androidMeshWorker() => const MethodChannel(
  'xveil/mesh_worker',
).invokeMethod<String>('bundledWorker');
