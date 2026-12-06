import 'package:flutter/material.dart';

/// Explicit ListView.padding replaces Flutter's automatic MediaQuery padding.
/// Preserve the page's design spacing AND the system navigation inset, without
/// re-adding the status-bar padding already handled by its app bar.
EdgeInsets safePagePadding(BuildContext context, EdgeInsets base) {
  final safe = MediaQuery.paddingOf(context);
  return base +
      EdgeInsets.only(left: safe.left, right: safe.right, bottom: safe.bottom);
}
