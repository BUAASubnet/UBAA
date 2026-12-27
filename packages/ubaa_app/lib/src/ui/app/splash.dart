import 'package:flutter/material.dart';

/// 启动页：保留旧版 UBAA 标题和标语。
class UbaaSplashView extends StatelessWidget {
  const UbaaSplashView({super.key});

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              'UBAA',
              style: textTheme.displayLarge?.copyWith(
                fontWeight: FontWeight.w500,
                fontSize: 72,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              'Make BUAA Great Again',
              style: textTheme.headlineMedium?.copyWith(
                fontWeight: FontWeight.w500,
                color: textTheme.bodyLarge?.color?.withValues(alpha: 0.8),
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

/// 退出登录过渡页：完整卸载主页壳体并阻止返回手势，避免静默冻结感。
class UbaaSigningOutView extends StatelessWidget {
  const UbaaSigningOutView({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: scheme.surface,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(height: 16),
              Text(
                '正在退出登录…',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
