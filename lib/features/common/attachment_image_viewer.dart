import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/storage/storage.dart';
import '../../state/providers.dart';

/// Keeps an attachment view tied to the storage that authorized the open.
/// A pushed page or dialog can still be mounted when its chat has gone away.
class AttachmentImageViewer extends ConsumerStatefulWidget {
  const AttachmentImageViewer({
    super.key,
    required this.owner,
    required this.builder,
  });

  final Storage owner;
  final WidgetBuilder builder;

  @override
  ConsumerState<AttachmentImageViewer> createState() =>
      _AttachmentImageViewerState();
}

class _AttachmentImageViewerState extends ConsumerState<AttachmentImageViewer> {
  bool _retired = false;

  @override
  void initState() {
    super.initState();
    ref.listenManual(storageProvider, (_, next) {
      if (identical(widget.owner, next) || _retired) return;
      _retired = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final route = ModalRoute.of(context);
        if (route != null && route.isActive && !route.isFirst) {
          route.navigator?.removeRoute(route);
        }
      });
    }, fireImmediately: true);
  }

  @override
  Widget build(BuildContext context) {
    final active = ref.watch(storageProvider);
    if (_retired || !identical(widget.owner, active)) {
      return const SizedBox.shrink();
    }
    return widget.builder(context);
  }
}
