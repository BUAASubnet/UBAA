import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

/// 宿主登录界面与交互式验证码弹窗协调器。
final class HostLoginPresenter {
  HostLoginPresenter({
    required AppController controller,
    required GlobalKey<NavigatorState> navigatorKey,
    required bool Function() isDisposed,
    required bool Function() isBackgrounded,
    required bool Function() privacyAccepted,
    required Future<void> Function() acceptPrivacy,
    required Future<bool> Function(AppLink) openAppLink,
  }) : _controller = controller,
       _navigatorKey = navigatorKey,
       _isDisposed = isDisposed,
       _isBackgrounded = isBackgrounded,
       _privacyAccepted = privacyAccepted,
       _acceptPrivacy = acceptPrivacy,
       _openAppLink = openAppLink {
    _controller.addListener(syncCaptchaDialog);
  }

  final AppController _controller;
  final GlobalKey<NavigatorState> _navigatorKey;
  final bool Function() _isDisposed;
  final bool Function() _isBackgrounded;
  final bool Function() _privacyAccepted;
  final Future<void> Function() _acceptPrivacy;
  final Future<bool> Function(AppLink) _openAppLink;

  DialogRoute<void>? _captchaDialogRoute;
  bool _captchaDialogScheduled = false;
  ModalRoute<dynamic>? _loginSheetRoute;
  UiError? _lastPresentedLoginError;

  Widget buildLoginView({bool inPlace = false, VoidCallback? onAuthenticated}) {
    final presentedError = _controller.error;
    if (presentedError == null) {
      _lastPresentedLoginError = null;
    } else if (!identical(presentedError, _lastPresentedLoginError)) {
      _lastPresentedLoginError = presentedError;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_isDisposed() && identical(_controller.error, presentedError)) {
          _controller.recordPresentedError(presentedError);
        }
      });
    }
    return UbaaLoginView(
      username: _controller.loginForm.username,
      password: _controller.loginForm.password,
      captcha: _controller.loginForm.captcha,
      verification: _controller.loginVerification,
      rememberPassword: _controller.loginForm.rememberPassword,
      autoLogin: _controller.loginForm.autoLogin,
      routePolicy: _controller.loginForm.routePolicy,
      error: _controller.error,
      onOpenAppLink: _openAppLink,
      onReadDiagnostics: _controller.exportDiagnostics,
      isLoading: _controller.isLoggingIn,
      credentialPersistenceAvailable:
          _controller.credentialPersistenceAvailable,
      onUsernameChanged: _controller.setUsername,
      onPasswordChanged: _controller.setPassword,
      onCaptchaChanged: _controller.setCaptcha,
      onRememberPasswordChanged: _controller.setRememberPassword,
      onAutoLoginChanged: _controller.setAutoLogin,
      privacyAccepted: _privacyAccepted(),
      onAcceptPrivacy: _acceptPrivacy,
      appServiceAvailable: _controller.appService.available,
      onSubmit: () => unawaited(() async {
        await _controller.submitLogin(preserveHome: inPlace);
        if (!_isDisposed() &&
            _controller.sessionRecoveryStatus == SessionRecoveryStatus.ready) {
          onAuthenticated?.call();
        }
      }()),
    );
  }

  void showInPlaceLogin(BuildContext context) {
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (sheetContext) {
          _loginSheetRoute = ModalRoute.of(sheetContext);
          return FractionallySizedBox(
            heightFactor: 0.95,
            child: AnimatedBuilder(
              animation: _controller,
              builder: (_, _) => buildLoginView(
                inPlace: true,
                onAuthenticated: () {
                  if (sheetContext.mounted) Navigator.of(sheetContext).pop();
                },
              ),
            ),
          );
        },
      ).whenComplete(() {
        _loginSheetRoute = null;
        _controller.cancelLoginVerification();
      }),
    );
  }

  void syncCaptchaDialog() {
    if (_isDisposed()) return;
    final state = _controller.loginVerification;
    if (_isBackgrounded() || state == null || !state.hasCaptcha) {
      final route = _captchaDialogRoute;
      if (route != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (route.isActive) route.navigator?.removeRoute(route);
        });
      }
      return;
    }
    if (_controller.isLoggingIn ||
        _captchaDialogRoute != null ||
        _captchaDialogScheduled) {
      return;
    }
    _captchaDialogScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _captchaDialogScheduled = false;
      if (_isDisposed() ||
          _isBackgrounded() ||
          _controller.isLoggingIn ||
          !(_controller.loginVerification?.hasCaptcha ?? false) ||
          _captchaDialogRoute != null) {
        return;
      }
      final navigator = _navigatorKey.currentState;
      if (navigator == null) return;
      final route = DialogRoute<void>(
        context: navigator.context,
        builder: (_) => AnimatedBuilder(
          animation: _controller,
          builder: (_, _) {
            final state = _controller.loginVerification;
            final pending = state?.routes
                .where(
                  (item) =>
                      item.status ==
                      LoginRouteVerificationStatus.captchaRequired,
                )
                .firstOrNull;
            if (pending == null) return const SizedBox.shrink();
            return UbaaCaptchaDialog(
              verification: pending,
              isLoading: _controller.isLoggingIn,
              onAnswerChanged: (answer) =>
                  _controller.setCaptchaAnswer(pending.route, answer),
              onRefresh: () =>
                  unawaited(_controller.refreshCaptcha(pending.route)),
              onCancel: _controller.cancelLoginVerification,
              onSubmit: () => unawaited(_submitCaptcha()),
            );
          },
        ),
      );
      _captchaDialogRoute = route;
      unawaited(
        navigator.push(route).whenComplete(() {
          if (identical(_captchaDialogRoute, route)) _captchaDialogRoute = null;
          if (!_isDisposed() &&
              (_controller.loginVerification?.hasCaptcha ?? false)) {
            _controller.cancelLoginVerification();
          }
        }),
      );
    });
  }

  Future<void> _submitCaptcha() async {
    await _controller.submitLogin(preserveHome: true);
    if (_isDisposed() ||
        _controller.sessionRecoveryStatus != SessionRecoveryStatus.ready) {
      return;
    }
    final sheet = _loginSheetRoute;
    if (sheet != null && sheet.isActive) sheet.navigator?.removeRoute(sheet);
  }

  void dispose() {
    _controller.removeListener(syncCaptchaDialog);
  }
}
