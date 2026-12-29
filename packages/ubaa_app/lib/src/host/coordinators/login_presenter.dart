import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';

import '../../ui/shared/dialogs/confirmation.dart' show accountConfirmation;

/// 宿主登录界面与本地重新登录面板协调器。
final class HostLoginPresenter {
  HostLoginPresenter({
    required AppSession session,
    required GlobalKey<NavigatorState> navigatorKey,
    Future<void> Function(LocalAccount)? clearPreferences,
    CredentialVault? credentialVault,
    required bool Function() isDisposed,
    required bool Function() privacyAccepted,
    required Future<void> Function() acceptPrivacy,
    required Future<bool> Function(AppLink) openAppLink,
    required bool Function() appServiceAvailable,
    this.issues,
    required String Function() readDiagnostics,
  }) : _session = session,
       _navigatorKey = navigatorKey,
       _credentialVault = credentialVault,
       _isDisposed = isDisposed,
       _privacyAccepted = privacyAccepted,
       _acceptPrivacy = acceptPrivacy,
       _openAppLink = openAppLink,
       _appServiceAvailable = appServiceAvailable,
       _readDiagnostics = readDiagnostics,
       _lastPhase = session.phase.value {
    if (clearPreferences != null) {
      session.configureAccountSwitch(
        confirm: _confirmSwitch,
        clearPreferences: clearPreferences,
      );
    }
    _session.phase.addListener(_handlePhaseChange);
    _session.loginVerification.addListener(_syncCaptchaDialog);
  }

  Future<bool> _confirmSwitch() async {
    final context = _navigatorKey.currentContext;
    if (context == null || _isDisposed()) return false;
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('切换账号并清除本机数据？'),
            content: Text(
              accountConfirmation(
                context,
                '切换为新账号将清除原账号在本机的全部缓存、AI 对话、个人记忆、自建日程、偏好设置、邮箱绑定、模型配置和保存的密码。学校服务器上的数据和云盘备份不受影响。',
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('清除并切换'),
              ),
            ],
          ),
        ) ??
        false;
  }

  final AppSession _session;
  final GlobalKey<NavigatorState> _navigatorKey;
  final CredentialVault? _credentialVault;
  final bool Function() _isDisposed;
  final bool Function() _privacyAccepted;
  final Future<void> Function() _acceptPrivacy;
  final Future<bool> Function(AppLink) _openAppLink;
  final bool Function() _appServiceAvailable;
  final UiIssueAccess? issues;
  final String Function() _readDiagnostics;

  AppPhase _lastPhase;
  final _formRevision = ValueNotifier<int>(0);
  String _username = '';
  String _password = '';
  String _captcha = '';
  bool _rememberPassword = false;
  bool _autoLogin = false;
  bool _inPlaceLoading = false;
  int _inPlaceGeneration = 0;
  bool _captchaDialogOpen = false;
  bool _captchaPopping = false;
  bool _captchaSubmitting = false;
  bool _inPlaceSheetOpen = false;
  AiTaskAuthentication? _inPlaceTask;
  ModalRoute<void>? _captchaRoute;
  ModalRoute<void>? _inPlaceRoute;

  bool get isInPlaceOpen => _inPlaceSheetOpen;

  void _removeRoute(Route<void>? route) {
    if (route != null && route.isActive) route.navigator?.removeRoute(route);
  }

  void _closeCaptcha(ModalRoute<void>? route) {
    if (route == null || _captchaPopping || !identical(route, _captchaRoute)) {
      return;
    }
    _captchaPopping = true;
    _removeRoute(route);
  }

  void _bumpForm() => _formRevision.value++;

  void _releaseFormSecrets() {
    if (_password.isEmpty && _captcha.isEmpty) return;
    _password = '';
    _captcha = '';
    if (!_isDisposed()) _bumpForm();
  }

  Future<void> restoreSavedCredential() async {
    final vault = _credentialVault;
    if (vault == null || !vault.isAvailable) return;
    try {
      final saved = await vault.read();
      if (_isDisposed()) return;
      if (saved == null) {
        if (_lastPhase == AppPhase.home) {
          _username = '';
          _password = '';
          _rememberPassword = false;
          _autoLogin = false;
          _bumpForm();
        }
        return;
      }
      if (_username.isEmpty && _password.isEmpty) {
        _username = saved.username;
        _password = saved.password;
        _rememberPassword = true;
        _autoLogin = saved.autoLogin;
        _bumpForm();
      }
    } on Object catch (error, stack) {
      if (!_isDisposed()) {
        _session.diagnostics.record(
          operation: DiagnosticOperation.initialization,
          error: UbaaErrorMapper.fromObject(error),
          cause: error,
          stackTrace: stack,
          initializationStage: DiagnosticInitializationStage.credentialRestore,
        );
      }
    }
  }

  void _handlePhaseChange() {
    final next = _session.phase.value;
    final previous = _lastPhase;
    _lastPhase = next;
    if (next == AppPhase.home) _releaseFormSecrets();
    if (next == AppPhase.login && previous == AppPhase.signingOut) {
      unawaited(_resetOnLogout());
    }
  }

  Future<void> _resetOnLogout() async {
    _releaseFormSecrets();
    final revision = _formRevision.value;
    final vault = _credentialVault;
    Credential? saved;
    if (vault != null && vault.isAvailable) {
      try {
        saved = await vault.read();
      } on Object catch (error, stack) {
        if (!_isDisposed() && _session.phase.value == AppPhase.login) {
          _session.diagnostics.capture(DiagnosticOperation.login, error, stack);
        }
        saved = null;
      }
    }
    if (_isDisposed() ||
        _session.phase.value != AppPhase.login ||
        revision != _formRevision.value) {
      return;
    }
    _username = saved?.username ?? '';
    _password = saved?.password ?? '';
    _captcha = '';
    _rememberPassword = saved != null;
    _autoLogin = saved?.autoLogin ?? false;
    _bumpForm();
  }

  void _syncCaptchaDialog() {
    if (_isDisposed() || _captchaDialogOpen) return;
    final verification = _session.loginVerification.value;
    if (verification == null || !verification.hasCaptcha) return;
    final context = _navigatorKey.currentContext;
    if (context == null || !context.mounted) return;
    // AppSession 已持有此次验证码尝试所需的输入。
    _releaseFormSecrets();
    _captchaDialogOpen = true;
    unawaited(
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) {
          final dialog = _captchaRoute = ModalRoute.of<void>(dialogContext);
          return ListenableBuilder(
            listenable: Listenable.merge([
              _session.loginVerification,
              _session.phase,
              _formRevision,
            ]),
            builder: (_, _) {
              final current = _session.loginVerification.value;
              final route = current?.routes
                  .where(
                    (r) =>
                        r.status ==
                        LoginRouteVerificationStatus.captchaRequired,
                  )
                  .firstOrNull;
              if (route == null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  _closeCaptcha(dialog);
                });
                return const SizedBox.shrink();
              }
              return UbaaCaptchaDialog(
                verification: route,
                isLoading:
                    _inPlaceLoading ||
                    _captchaSubmitting ||
                    _session.phase.value == AppPhase.loggingIn,
                onAnswerChanged: (value) =>
                    _session.setLoginCaptchaAnswer(route.route, value),
                onRefresh: () =>
                    unawaited(_session.refreshLoginCaptcha(route.route)),
                onSubmit: () => unawaited(_submitCaptcha(dialog)),
                onCancel: () {
                  _session.cancelLoginCaptcha();
                  _closeCaptcha(dialog);
                },
              );
            },
          );
        },
      ).whenComplete(() {
        _captchaRoute = null;
        _captchaPopping = false;
        _captchaDialogOpen = false;
        if (!_isDisposed() &&
            _session.loginVerification.value?.hasCaptcha == true) {
          _session.cancelLoginCaptcha();
        }
      }),
    );
  }

  Future<void> _submitCaptcha(ModalRoute<void>? dialog) async {
    if (_captchaSubmitting || _captchaPopping || dialog?.isActive != true) {
      return;
    }
    final sheet = _inPlaceRoute;
    _captchaSubmitting = true;
    _bumpForm();
    try {
      await _session.submitLoginCaptcha();
      if (!_isDisposed() &&
          _session.loginVerification.value == null &&
          _session.error.value == null &&
          _session.phase.value == AppPhase.home) {
        _closeCaptcha(dialog);
        _removeRoute(sheet);
      }
    } on Object {
      // 登录错误由会话和验证码路由状态展示。
    } finally {
      _captchaSubmitting = false;
      if (!_isDisposed()) _bumpForm();
    }
  }

  Widget buildLoginView({
    bool inPlace = false,
    VoidCallback? onAuthenticated,
  }) => ListenableBuilder(
    listenable: Listenable.merge([
      _formRevision,
      _session.phase,
      _session.error,
      _session.loginVerification,
    ]),
    builder: (context, _) {
      final view = _loginForm(inPlace, onAuthenticated);
      final ancestor = UiDiagnosticsScope.of(context);
      if (issues == null || identical(ancestor?.issues, issues)) return view;
      return UiDiagnosticsScope(
        issues: issues,
        exportReport: ancestor?.exportReport,
        exportLabel: ancestor?.exportLabel ?? '分享诊断报告',
        onLogin: ancestor?.onLogin,
        openAppLink: ancestor?.openAppLink,
        child: view,
      );
    },
  );

  Widget _loginForm(bool inPlace, VoidCallback? onAuthenticated) =>
      UbaaLoginView(
        username: _username,
        password: _password,
        captcha: _captcha,
        rememberPassword: _rememberPassword,
        autoLogin: _autoLogin,
        error: _session.error.value,
        verification: _session.loginVerification.value,
        onOpenAppLink: _openAppLink,
        onReadDiagnostics: _readDiagnostics,
        isLoading: inPlace
            ? _inPlaceLoading || _captchaSubmitting
            : _session.phase.value == AppPhase.loggingIn,
        credentialPersistenceAvailable: _credentialVault != null,
        onUsernameChanged: inPlace
            ? null
            : (value) {
                _username = value;
                _bumpForm();
              },
        onPasswordChanged: (value) {
          _password = value;
          _bumpForm();
        },
        onCaptchaChanged: (value) {
          _captcha = value;
          _bumpForm();
        },
        onRememberPasswordChanged: (value) {
          _rememberPassword = value;
          if (!value) _autoLogin = false;
          _bumpForm();
        },
        onAutoLoginChanged: (value) {
          _autoLogin = value;
          if (value) _rememberPassword = true;
          _bumpForm();
        },
        privacyAccepted: _privacyAccepted(),
        onAcceptPrivacy: _acceptPrivacy,
        appServiceAvailable: _appServiceAvailable(),
        onSubmit: () => unawaited(() async {
          final input = LoginInput(
            username: _username,
            password: _password,
            rememberPassword: _rememberPassword,
            autoLogin: _autoLogin,
          );
          if (inPlace) {
            if (_inPlaceLoading || _captchaSubmitting) return;
            final generation = ++_inPlaceGeneration;
            _inPlaceLoading = true;
            _bumpForm();
            try {
              await _session.reauthenticateInPlace(input, task: _inPlaceTask);
              // 此时已完成登录，或已把当前任务交给会话中的验证码尝试。
              if (generation == _inPlaceGeneration) _inPlaceTask = null;
              if (!_isDisposed() &&
                  generation == _inPlaceGeneration &&
                  _session.loginVerification.value == null &&
                  _session.error.value == null) {
                onAuthenticated?.call();
              }
            } on Object {
              // 表单允许重新登录，但不能用失败的交接恢复任务。
              if (generation == _inPlaceGeneration) _cancelTask();
            } finally {
              if (!_isDisposed() && generation == _inPlaceGeneration) {
                _inPlaceLoading = false;
                _bumpForm();
              }
            }
            return;
          }
          try {
            await _session.login(input);
            if (!_isDisposed() &&
                _session.phase.value == AppPhase.home &&
                _session.loginVerification.value == null) {
              onAuthenticated?.call();
            }
          } on Object {
            // 错误已记录在 session.error 并展示于登录表单。
          }
        }()),
      );

  void _cancelTask() {
    _inPlaceTask?.cancel();
    _inPlaceTask = null;
  }

  void showInPlaceLogin(BuildContext context, {AiTaskAuthentication? task}) {
    if (_isDisposed() ||
        !context.mounted ||
        _inPlaceSheetOpen ||
        _inPlaceLoading ||
        _captchaSubmitting) {
      if (!identical(task, _inPlaceTask)) task?.cancel();
      return;
    }
    final currentUser = _session.localAccountUsername;
    if (currentUser == null || currentUser.isEmpty) {
      task?.cancel();
      return;
    }
    _inPlaceTask = task;
    _inPlaceSheetOpen = true;
    _releaseFormSecrets();
    _username = currentUser;
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (sheetContext) {
          final sheet = _inPlaceRoute = ModalRoute.of<void>(sheetContext);
          void closeSheet() => _removeRoute(sheet);

          return FractionallySizedBox(
            heightFactor: 0.95,
            child: buildLoginView(inPlace: true, onAuthenticated: closeSheet),
          );
        },
      ).whenComplete(() {
        _cancelTask();
        _inPlaceRoute = null;
        _inPlaceSheetOpen = false;
        _inPlaceGeneration++;
        _inPlaceLoading = false;
        if (!_isDisposed()) _session.cancelLoginCaptcha();
        _releaseFormSecrets();
      }),
    );
  }

  void dispose() {
    _cancelTask();
    _password = '';
    _captcha = '';
    _session.phase.removeListener(_handlePhaseChange);
    _session.loginVerification.removeListener(_syncCaptchaDialog);
    _formRevision.dispose();
  }
}
