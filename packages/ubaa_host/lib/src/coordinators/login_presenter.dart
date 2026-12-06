import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

/// 宿主登录界面与本地重新登录面板协调器。
final class HostLoginPresenter {
  HostLoginPresenter({
    required AppSession session,
    required bool credentialPersistenceAvailable,
    CredentialVault? credentialVault,
    required bool Function() isDisposed,
    required bool Function() privacyAccepted,
    required Future<void> Function() acceptPrivacy,
    required Future<bool> Function(AppLink) openAppLink,
    required bool Function() appServiceAvailable,
    required String Function() readDiagnostics,
  }) : _session = session,
       _credentialPersistenceAvailable = credentialPersistenceAvailable,
       _credentialVault = credentialVault,
       _isDisposed = isDisposed,
       _privacyAccepted = privacyAccepted,
       _acceptPrivacy = acceptPrivacy,
       _openAppLink = openAppLink,
       _appServiceAvailable = appServiceAvailable,
       _readDiagnostics = readDiagnostics,
       _lastPhase = session.phase.value {
    _session.phase.addListener(_handlePhaseChange);
  }

  final AppSession _session;
  final bool _credentialPersistenceAvailable;
  final CredentialVault? _credentialVault;
  final bool Function() _isDisposed;
  final bool Function() _privacyAccepted;
  final Future<void> Function() _acceptPrivacy;
  final Future<bool> Function(AppLink) _openAppLink;
  final bool Function() _appServiceAvailable;
  final String Function() _readDiagnostics;

  AppPhase _lastPhase;
  final _formRevision = ValueNotifier<int>(0);
  String _username = '';
  String _password = '';
  String _captcha = '';
  bool _rememberPassword = false;
  bool _autoLogin = false;

  void _bumpForm() => _formRevision.value++;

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
    } on Object {
      // 忽略本地凭据读取失败，回退空白登录表单。
    }
  }

  void _handlePhaseChange() {
    final next = _session.phase.value;
    final previous = _lastPhase;
    _lastPhase = next;
    if (next == AppPhase.login && previous == AppPhase.home) {
      unawaited(_resetOnLogout());
    }
  }

  Future<void> _resetOnLogout() async {
    final vault = _credentialVault;
    Credential? saved;
    if (vault != null && vault.isAvailable) {
      try {
        saved = await vault.read();
      } on Object {
        saved = null;
      }
    }
    if (_isDisposed()) return;
    _username = saved?.username ?? '';
    _password = saved?.password ?? '';
    _captcha = '';
    _rememberPassword = saved != null;
    _autoLogin = saved?.autoLogin ?? false;
    _bumpForm();
  }

  Widget buildLoginView({VoidCallback? onAuthenticated}) => ListenableBuilder(
    listenable: Listenable.merge([
      _formRevision,
      _session.phase,
      _session.error,
    ]),
    builder: (context, _) => UbaaLoginView(
      username: _username,
      password: _password,
      captcha: _captcha,
      rememberPassword: _rememberPassword,
      autoLogin: _autoLogin,
      error: _session.error.value,
      onOpenAppLink: _openAppLink,
      onReadDiagnostics: _readDiagnostics,
      isLoading: _session.phase.value == AppPhase.loggingIn,
      credentialPersistenceAvailable: _credentialPersistenceAvailable,
      onUsernameChanged: (value) {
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
        try {
          await _session.login(
            LoginInput(
              username: _username,
              password: _password,
              rememberPassword: _rememberPassword,
              autoLogin: _autoLogin,
            ),
          );
          if (!_isDisposed() && _session.phase.value == AppPhase.home) {
            onAuthenticated?.call();
          }
        } on Object {
          // 错误已记录在 session.error 并展示于登录表单。
        }
      }()),
    ),
  );

  void showInPlaceLogin(BuildContext context) {
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (sheetContext) => FractionallySizedBox(
          heightFactor: 0.95,
          child: buildLoginView(
            onAuthenticated: () {
              if (sheetContext.mounted) Navigator.of(sheetContext).pop();
            },
          ),
        ),
      ),
    );
  }

  void dispose() {
    _session.phase.removeListener(_handlePhaseChange);
    _formRevision.dispose();
  }
}
