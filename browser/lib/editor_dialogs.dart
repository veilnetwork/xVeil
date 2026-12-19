import 'package:flutter/material.dart';

// Keep a handle to the exact editor and any nested picker. An access
// change must never dismiss an unrelated route above the document.
class EditorDialogs {
  final _open = <Route<dynamic>, bool Function(Map<String, dynamic>)>{};

  Future<T?> show<T>({
    required BuildContext context,
    required WidgetBuilder builder,
    Map<String, dynamic>? document,
    bool Function(Map<String, dynamic>)? matches,
  }) async {
    if (document == null && matches == null) {
      return showDialog<T>(context: context, builder: builder);
    }
    final route = DialogRoute<T>(context: context, builder: builder);
    _open[route] =
        matches ??
        (d) =>
            d['id'] == document!['id'] &&
            d['grant'] == document['grant'] &&
            d['editor'] == true;
    try {
      return await Navigator.of(context, rootNavigator: true).push(route);
    } finally {
      _open.remove(route);
    }
  }

  bool reconcile(Iterable<Map<String, dynamic>> items) {
    var dismissed = false;
    for (final route in _open.keys.toList().reversed) {
      if (items.any(_open[route]!)) continue;
      _open.remove(route);
      if (route.isActive) {
        route.navigator!.removeRoute(route);
        dismissed = true;
      }
    }
    return dismissed;
  }
}
