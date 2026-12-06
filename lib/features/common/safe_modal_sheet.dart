import 'package:flutter/material.dart';

/// Modal sheets are edge-to-edge by default. Flutter's route-level
/// useSafeArea protects the top and sides only; it deliberately leaves the
/// bottom system navigation inset to the content.
///
/// Keep both protections in one place. The sheet background may extend to the
/// bottom edge, but no interactive content can sit under the navigation bar.
/// The inner Builder receives the consumed padding, so existing SafeArea
/// widgets do not add the inset a second time. Forms still handle IME insets
/// independently, when the keyboard replaces the bottom system bar.
Future<T?> showAppModalBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool isScrollControlled = false,
  bool? showDragHandle,
  BoxConstraints? constraints,
}) => showModalBottomSheet<T>(
  context: context,
  isScrollControlled: isScrollControlled,
  useSafeArea: true,
  showDragHandle: showDragHandle,
  constraints: constraints,
  builder: (_) => SafeArea(
    top: false,
    left: false,
    right: false,
    child: Builder(builder: builder),
  ),
);
