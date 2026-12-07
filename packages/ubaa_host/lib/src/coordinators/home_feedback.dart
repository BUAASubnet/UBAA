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
    VoidCallback? onUpdateRequired,
  }) : _session = session,
       _messengerKey = messengerKey,
       _navigatorKey = navigatorKey,
       _isDisposed = isDisposed,
       _onUpdateRequired = onUpdateRequired {
    _session.error.addListener(_show);
  }

  final AppSession _session;
  final GlobalKey<ScaffoldMessengerState> _messengerKey;
  final GlobalKey<NavigatorState> _navigatorKey;
  final bool Function() _isDisposed;
  final VoidCallback? _onUpdateRequired;

  UiError? _scheduled;
  UiError? _lastShown;

  void _show() {
    if (_isDisposed() || _session.phase.value != AppPhase.home) return;
    final error = _session.error.value;
    if (error == null ||
        identical(error, _scheduled) ||
        identical(error, _lastShown)) {
      return;
    }
    _scheduled = error;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_scheduled, error)) _scheduled = null;
      if (_isDisposed() ||
          _session.phase.value != AppPhase.home ||
          !identical(_session.error.value, error)) {
        return;
      }
      if (error.code == UbaaErrorCode.updateRequired) {
        _session.clearError();
        _onUpdateRequired?.call();
        return;
      }
      final messenger = _messengerKey.currentState;
      if (messenger == null) return;
      _lastShown = error;
      UbaaFeedback.showOn(
        messenger,
        error.message,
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
