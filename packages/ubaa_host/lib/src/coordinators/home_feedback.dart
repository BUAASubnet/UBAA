import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

/// 宿主首页错误提示与去重消费协调器。
final class HostHomeFeedback {
  HostHomeFeedback({
    required AppSession session,
    required GlobalKey<ScaffoldMessengerState> messengerKey,
    required GlobalKey<NavigatorState> navigatorKey,
    required bool Function() isDisposed,
    bool Function()? suppressErrorToast,
    VoidCallback? onUpdateRequired,
  }) : _session = session,
       _messengerKey = messengerKey,
       _navigatorKey = navigatorKey,
       _isDisposed = isDisposed,
       _suppressErrorToast = suppressErrorToast,
       _onUpdateRequired = onUpdateRequired {
    _session.error.addListener(_show);
  }

  final AppSession _session;
  final GlobalKey<ScaffoldMessengerState> _messengerKey;
  final GlobalKey<NavigatorState> _navigatorKey;
  final bool Function() _isDisposed;
  final bool Function()? _suppressErrorToast;
  final VoidCallback? _onUpdateRequired;

  UiError? _scheduled;
  UiError? _lastShown;

  void _show() {
    if (_isDisposed()) return;
    final error = _session.error.value;
    if (error == null ||
        identical(error, _scheduled) ||
        identical(error, _lastShown)) {
      return;
    }
    final isUpdateRequired = error.code == UbaaErrorCode.updateRequired;
    if (!isUpdateRequired &&
        (_session.phase.value != AppPhase.home ||
            (_suppressErrorToast?.call() ?? false))) {
      return;
    }
    _scheduled = error;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_scheduled, error)) _scheduled = null;
      if (_isDisposed() || !identical(_session.error.value, error)) {
        return;
      }
      if (isUpdateRequired) {
        _session.clearError();
        _onUpdateRequired?.call();
        return;
      }
      if (_session.phase.value != AppPhase.home ||
          (_suppressErrorToast?.call() ?? false)) {
        return;
      }
      final messenger = _messengerKey.currentState;
      if (messenger == null) return;
      _lastShown = error;
      UbaaFeedback.showOn(
        messenger,
        error.message,
        error: error,
        kind: UbaaFeedbackKind.error,
        onDetails: switch (_navigatorKey.currentState?.overlay?.context) {
          final context? => uiErrorDetailsAction(context, error),
          _ => null,
        },
      );
      _session.clearError();
    });
  }

  void dispose() {
    _session.error.removeListener(_show);
  }
}
