import 'dart:async';

import 'package:flutter/material.dart';

import '../theme.dart' show UbaaTheme;

enum UbaaFeedbackKind { info, success, warning, error }

Color _feedbackIconColor(UbaaFeedbackKind kind, ColorScheme colors) =>
    switch (kind) {
      UbaaFeedbackKind.error => colors.error,
      UbaaFeedbackKind.warning => UbaaTheme.warning(colors),
      UbaaFeedbackKind.success || UbaaFeedbackKind.info => colors.primary,
    };

/// 在带底部输入栏的页面（如对话页）内，将非持久短提示固定在内容区顶部，
/// 避免遮挡底部输入框或最新消息的操作按钮。
class UbaaTopFeedbackHost extends StatefulWidget {
  const UbaaTopFeedbackHost({required this.child, super.key});

  final Widget child;

  static bool tryShow(
    BuildContext context,
    String message, {
    required UbaaFeedbackKind kind,
    VoidCallback? onDetails,
  }) {
    final state = context.findAncestorStateOfType<_UbaaTopFeedbackHostState>();
    if (state == null) return false;
    state.show(message, kind: kind, onDetails: onDetails);
    return true;
  }

  @override
  State<UbaaTopFeedbackHost> createState() => _UbaaTopFeedbackHostState();
}

class _UbaaTopFeedbackHostState extends State<UbaaTopFeedbackHost> {
  Timer? _timer;
  String? _message;
  UbaaFeedbackKind _kind = UbaaFeedbackKind.info;
  VoidCallback? _onDetails;

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void show(
    String message, {
    required UbaaFeedbackKind kind,
    VoidCallback? onDetails,
  }) {
    final trimmed = message.trim();
    if (trimmed.isEmpty) return;
    _timer?.cancel();
    final attention =
        kind == UbaaFeedbackKind.warning || kind == UbaaFeedbackKind.error;
    setState(() {
      _message = trimmed;
      _kind = kind;
      _onDetails = onDetails;
    });
    _timer = Timer(Duration(seconds: attention ? 6 : 3), _dismiss);
  }

  void _dismiss() {
    _timer?.cancel();
    _timer = null;
    if (mounted && _message != null) {
      setState(() {
        _message = null;
        _onDetails = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final message = _message;
    final attention =
        _kind == UbaaFeedbackKind.warning || _kind == UbaaFeedbackKind.error;
    final icon = switch (_kind) {
      UbaaFeedbackKind.success => Icons.check_circle_outline,
      UbaaFeedbackKind.warning => Icons.info_outline,
      UbaaFeedbackKind.error => Icons.error_outline,
      UbaaFeedbackKind.info => Icons.info_outline,
    };
    return Stack(
      children: [
        widget.child,
        if (message != null)
          Positioned(
            top: 8,
            left: 16,
            right: 16,
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Material(
                  key: const ValueKey('ubaa-top-feedback'),
                  color: colors.surfaceContainerHigh,
                  elevation: 4,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                    side: BorderSide(color: colors.outlineVariant),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          icon,
                          size: 20,
                          color: _feedbackIconColor(_kind, colors),
                        ),
                        const SizedBox(width: 10),
                        Flexible(
                          child: Text(
                            message,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.onSurface,
                            ),
                          ),
                        ),
                        if (_onDetails != null)
                          TextButton(
                            onPressed: () {
                              final cb = _onDetails;
                              _dismiss();
                              cb?.call();
                            },
                            child: const Text('错误详情'),
                          ),
                        if (attention)
                          IconButton(
                            tooltip: '关闭提示',
                            visualDensity: VisualDensity.compact,
                            iconSize: 18,
                            color: colors.onSurfaceVariant,
                            onPressed: _dismiss,
                            icon: const Icon(Icons.close),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 绘制应用统一的短提示；详情动作由调用方提供。
void uiShowFeedbackNotice(
  ScaffoldMessengerState messenger,
  String message, {
  UbaaFeedbackKind kind = UbaaFeedbackKind.info,
  VoidCallback? onDetails,
  bool persistent = false,
}) {
  if (!messenger.mounted || message.trim().isEmpty) return;
  final context = messenger.context;
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  final attention =
      kind == UbaaFeedbackKind.warning || kind == UbaaFeedbackKind.error;
  final icon = switch (kind) {
    UbaaFeedbackKind.success => Icons.check_circle_outline,
    UbaaFeedbackKind.warning => Icons.info_outline,
    UbaaFeedbackKind.error => Icons.error_outline,
    UbaaFeedbackKind.info => Icons.info_outline,
  };
  if (persistent) {
    messenger
      ..removeCurrentMaterialBanner()
      ..showMaterialBanner(
        MaterialBanner(
          leading: Icon(icon, color: _feedbackIconColor(kind, colors)),
          content: Text(message),
          backgroundColor: colors.errorContainer,
          actions: [
            if (onDetails != null)
              TextButton(onPressed: onDetails, child: const Text('错误详情')),
            TextButton(
              onPressed: messenger.hideCurrentMaterialBanner,
              child: const Text('知道了'),
            ),
          ],
        ),
      );
    return;
  }
  // 新反馈替换旧消息，避免多次点击后排成长队。
  messenger
    ..clearSnackBars()
    ..removeCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        width: (MediaQuery.sizeOf(context).width - 32).clamp(1, 420).toDouble(),
        duration: Duration(seconds: attention ? 6 : 3),
        persist: attention && MediaQuery.accessibleNavigationOf(context),
        backgroundColor: colors.surfaceContainerHigh,
        elevation: 4,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colors.outlineVariant),
        ),
        showCloseIcon: attention,
        closeIconColor: colors.onSurfaceVariant,
        action: onDetails == null
            ? null
            : SnackBarAction(
                label: '错误详情',
                textColor: colors.onPrimaryContainer,
                onPressed: onDetails,
              ),
        content: Row(
          children: [
            Icon(icon, size: 20, color: _feedbackIconColor(kind, colors)),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurface,
                ),
              ),
            ),
          ],
        ),
      ),
    );
}
