import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

/// 宿主首页错误提示与去重消费协调器。
final class HostHomeFeedback {
  HostHomeFeedback({
    required AppController controller,
    required GlobalKey<ScaffoldMessengerState> messengerKey,
    required GlobalKey<NavigatorState> navigatorKey,
    required bool Function() isDisposed,
  }) : _controller = controller,
       _messengerKey = messengerKey,
       _navigatorKey = navigatorKey,
       _isDisposed = isDisposed {
    _controller.addListener(_show);
  }

  final AppController _controller;
  final GlobalKey<ScaffoldMessengerState> _messengerKey;
  final GlobalKey<NavigatorState> _navigatorKey;
  final bool Function() _isDisposed;

  UiError? _scheduled;

  void _show() {
    if (_isDisposed() || _controller.phase != AppPhase.home) return;
    final error = _controller.error;
    if (error == null || identical(error, _scheduled)) return;
    _scheduled = error;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_scheduled, error)) {
        _scheduled = null;
      }
      if (_isDisposed() ||
          _controller.phase != AppPhase.home ||
          !identical(_controller.error, error)) {
        return;
      }
      if (error.code == UbaaErrorCode.updateRequired) {
        // 门控由应用服务状态和主动操作信号呈现；清掉全局错误以允许下次恢复。
        _controller.clearError();
        return;
      }
      final messenger = _messengerKey.currentState;
      if (messenger == null) return;
      // 首页绘制完成后消费一次，避免各只读来源的刷新反复显示同一提示。
      _controller.recordPresentedError(error);
      _controller.clearError();
      UbaaFeedback.showOn(
        messenger,
        error.message,
        kind: UbaaFeedbackKind.error,
        onDetails: switch (_navigatorKey.currentState?.overlay?.context) {
          final context? => uiErrorDetailsAction(context, error),
          _ => null,
        },
      );
    });
  }

  void dispose() {
    _controller.removeListener(_show);
  }
}
