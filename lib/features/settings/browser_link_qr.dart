import 'dart:async';

import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/browser_link_qr.dart';
import '../../l10n/app_localizations.dart';

class BrowserLinkQr extends StatefulWidget {
  const BrowserLinkQr(this.uri, {super.key});
  final String uri;

  @override
  State<BrowserLinkQr> createState() => _BrowserLinkQrState();
}

class _BrowserLinkQrState extends State<BrowserLinkQr> {
  late final frames = browserLinkFrames(widget.uri);
  int index = 0;
  Timer? timer;
  bool? auto;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    schedule();
  }

  void schedule() {
    timer?.cancel();
    if (frames.length > 1 &&
        (auto ?? !MediaQuery.disableAnimationsOf(context))) {
      timer = Timer.periodic(
        const Duration(seconds: 1),
        (_) => advance(1, manual: false),
      );
    } else {
      timer = null;
    }
  }

  void advance(int step, {bool manual = true}) => setState(() {
    if (manual) {
      auto = false;
      schedule();
    }
    index = (index + step) % frames.length;
  });

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppL10n.of(context);
    final material = MaterialLocalizations.of(context);
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 450),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(child: Text(l.browserLinkQrHint)),
                  const CloseButton(),
                ],
              ),
              if (frames.isNotEmpty) ...[
                QrImageView(
                  data: frames[index],
                  backgroundColor: Colors.white,
                  padding: const EdgeInsets.all(22),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      tooltip: material.previousPageTooltip,
                      onPressed: () => advance(-1),
                      icon: const Icon(Icons.chevron_left),
                    ),
                    Text('${index + 1} / ${frames.length}'),
                    IconButton(
                      tooltip: timer == null ? l.actionContinue : l.mediaPause,
                      onPressed: () => setState(() {
                        auto = timer == null;
                        schedule();
                      }),
                      icon: Icon(
                        timer == null ? Icons.play_arrow : Icons.pause,
                      ),
                    ),
                    IconButton(
                      tooltip: material.nextPageTooltip,
                      onPressed: () => advance(1),
                      icon: const Icon(Icons.chevron_right),
                    ),
                  ],
                ),
              ] else
                Text(l.devicesQrTooLarge),
            ],
          ),
        ),
      ),
    );
  }
}
