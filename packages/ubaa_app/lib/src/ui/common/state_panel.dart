import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';
import 'error_card.dart'
    show UiDiagnosticsScope, uiErrorDetailsAction, uiErrorVisualTone;

/// 全应用统一的空状态与整页提示：圆形图标、标题、说明和一个可选操作。
///
/// 整页使用默认尺寸；列表或卡片内使用 [compact]，缩小图标与留白。
/// 卡片上的错误继续使用 FriendlyErrorCard，行内重试使用 [UiInlineRetry]。
class UiStatePanel extends StatelessWidget {
  const UiStatePanel({
    super.key,
    required this.icon,
    required this.title,
    this.detail,
    this.action,
    this.actionIcon,
    this.onAction,
    this.error,
    this.compact = false,
  });

  const UiStatePanel.noMatches({
    super.key,
    required this.title,
    this.detail,
    String? action,
    VoidCallback? onReset,
    this.compact = false,
  }) : icon = Icons.search_off_rounded,
       action = action ?? (onReset != null ? '重置筛选' : null),
       actionIcon = null,
       onAction = onReset,
       error = null;

  final IconData icon;
  final String title;
  final String? detail, action;
  final IconData? actionIcon;
  final VoidCallback? onAction;
  final UiError? error;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final size = compact ? 56.0 : 72.0;
    final login = UiDiagnosticsScope.of(context)?.onLogin;
    final useLogin =
        error?.action == UiErrorAction.login &&
        login != null &&
        (action == null || action == '重试');
    final label = useLogin ? '重新登录' : action;
    final callback = useLogin ? () => login(context) : onAction;
    final buttonIcon = useLogin ? null : actionIcon;
    final isDark = theme.brightness == Brightness.dark;
    final errorAccent = error == null
        ? null
        : uiErrorVisualTone(error!, colors).accent;
    return Center(
      child: Padding(
        padding: EdgeInsets.all(compact ? 24 : 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                color: errorAccent == null
                    ? colors.surfaceContainerHigh
                    : errorAccent.withValues(alpha: isDark ? 0.16 : 0.10),
                shape: BoxShape.circle,
              ),
              child: Icon(
                icon,
                size: size / 2,
                color: errorAccent ?? colors.onSurfaceVariant,
              ),
            ),
            SizedBox(height: compact ? 12 : 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium,
            ),
            if (detail != null) ...[
              const SizedBox(height: 6),
              Text(
                detail!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
            if (label != null) ...[
              SizedBox(height: compact ? 16 : 20),
              buttonIcon == null
                  ? FilledButton.tonal(onPressed: callback, child: Text(label))
                  : FilledButton.tonalIcon(
                      onPressed: callback,
                      icon: Icon(buttonIcon),
                      label: Text(label),
                    ),
            ],
            if (uiErrorDetailsAction(context, error) case final details?) ...[
              const SizedBox(height: 4),
              TextButton(onPressed: details, child: const Text('错误详情')),
            ],
          ],
        ),
      ),
    );
  }
}

/// 行内错误：说明文字在左，「重试」文字按钮在右。
class UiInlineRetry extends StatelessWidget {
  const UiInlineRetry({
    super.key,
    required this.message,
    this.onRetry,
    this.error,
    this.label = '重试',
  });
  final String message;
  final VoidCallback? onRetry;
  final UiError? error;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final login = UiDiagnosticsScope.of(context)?.onLogin;
    final useLogin = error?.action == UiErrorAction.login && login != null;
    final actionLabel = useLogin ? '重新登录' : label;
    final actionCallback = useLogin ? () => login(context) : onRetry;
    final colors = theme.colorScheme;
    final tone = error == null
        ? (accent: colors.error, icon: Icons.error_outline_rounded)
        : uiErrorVisualTone(error!, colors);
    return Row(
      children: [
        Icon(tone.icon, size: 18, color: tone.accent),
        const SizedBox(width: 8),
        Expanded(child: Text(message, style: theme.textTheme.bodyMedium)),
        if (uiErrorDetailsAction(context, error) case final details?)
          IconButton(
            tooltip: '错误详情',
            onPressed: details,
            icon: const Icon(Icons.info_outline, size: 18),
          ),
        if (actionCallback != null)
          TextButton(onPressed: actionCallback, child: Text(actionLabel)),
      ],
    );
  }
}
