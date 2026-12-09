import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

Widget withRefreshShortcuts(Widget child, Future<void> Function()? onRefresh) {
  return Focus(
    autofocus: true,
    onKeyEvent: (node, event) {
      if (onRefresh == null || event is! KeyDownEvent) {
        return KeyEventResult.ignored;
      }
      final focused = FocusManager.instance.primaryFocus?.context;
      if (focused?.widget is EditableText ||
          focused?.findAncestorStateOfType<EditableTextState>() != null) {
        return KeyEventResult.ignored;
      }
      const shortcuts = [
        SingleActivator(LogicalKeyboardKey.keyR, meta: true),
        SingleActivator(LogicalKeyboardKey.keyR, control: true),
      ];
      if (!shortcuts.any(
        (key) => key.accepts(event, HardwareKeyboard.instance),
      )) {
        return KeyEventResult.ignored;
      }
      unawaited(onRefresh());
      return KeyEventResult.handled;
    },
    child: child,
  );
}
