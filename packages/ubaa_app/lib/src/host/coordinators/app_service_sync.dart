import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/app_service_host.dart';
import 'package:ubaa_app/ubaa_app.dart' show DiagnosticCalls;
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ui.dart';

const _acceptedPrivacyVersionKey =
    'flutter.ubaa.preferences.accepted_privacy_version';

/// 宿主应用服务隐私协议状态与恢复入口协调器。
final class HostAppServiceSync {
  HostAppServiceSync({
    this.diagnostics,
    this.onPrivacyAccepted,
    Future<AppBootstrapBackend?> Function()? retryOpen,
    required PreferenceValues preferences,
    required GlobalKey<NavigatorState> navigatorKey,
    required bool Function() isDisposed,
    required bool Function() isBackgrounded,
    required VoidCallback onChanged,
    Future<void> Function({required bool force})? onRefreshBootstrap,
    void Function(AppServiceView view)? onViewUpdated,
    AppBootstrapBackend? appService,
  }) : _retryOpen = retryOpen,
       _preferences = preferences,
       _navigatorKey = navigatorKey,
       _isDisposed = isDisposed,
       _isBackgrounded = isBackgrounded,
       _onChanged = onChanged,
       _onRefreshBootstrap = onRefreshBootstrap,
       _onViewUpdated = onViewUpdated,
       _appService = appService;

  static const _interval = Duration(minutes: 30);

  final LocalDiagnostics? diagnostics;
  void _recordFailure(Object error, StackTrace stack) {
    if (!_isDisposed()) {
      diagnostics?.capture(
        DiagnosticOperation.appService,
        error,
        stack,
        background: true,
      );
    }
  }

  final PreferenceValues _preferences;
  final GlobalKey<NavigatorState> _navigatorKey;
  final bool Function() _isDisposed;
  final bool Function() _isBackgrounded;
  final VoidCallback _onChanged;
  final Future<void> Function({required bool force})? _onRefreshBootstrap;
  final void Function(AppServiceView view)? _onViewUpdated;
  AppBootstrapBackend? _appService;
  AppBootstrapBackend? get backend => _appService;
  final VoidCallback? onPrivacyAccepted;
  Future<AppBootstrapBackend?> Function()? _retryOpen;

  Future<void> _retryIfNeeded() async {
    final retry = _retryOpen;
    if (_appService != null || retry == null || _isDisposed()) return;
    _retryOpen = null;
    try {
      _appService = await retry();
      if (!_isDisposed()) startPeriodic();
    } on Object catch (error, stack) {
      _recordFailure(error, stack);
    }
  }

  Timer? _timer;
  bool _busy = false;
  bool _privacyAccepted = false;

  bool get privacyAccepted => _privacyAccepted;
  bool get appServiceAvailable => _appService != null;

  void startPeriodic() {
    if (_appService == null) return;
    _timer ??= Timer.periodic(_interval, (_) {
      if (_isBackgrounded()) return;
      unawaited(attempt(force: false));
      unawaited(
        _onRefreshBootstrap?.call(force: false) ?? Future<void>.value(),
      );
    });
  }

  Future<void> attempt({required bool force}) async {
    final service = _appService;
    if (_isDisposed() || _busy || service == null) return;
    _busy = true;
    try {
      final erase = await service.uploadAppService(force: force);
      if (!_isDisposed() && erase != AppServiceEraseOutcome.unavailable) {
        try {
          final state = await service.appServiceState();
          if (!_isDisposed()) _onViewUpdated?.call(state);
        } on Object catch (error, stack) {
          _recordFailure(error, stack);
        }
      }
    } on Object catch (error, stack) {
      if (!_isDisposed()) {
        diagnostics?.capture(
          DiagnosticOperation.telemetry,
          error,
          stack,
          background: true,
        );
      }
      // 统计服务失败不影响启动、前台恢复或业务输出。
    } finally {
      _busy = false;
    }
  }

  Future<void> initialize({
    required Future<bool> Function() shouldPromptAtStartup,
    required Future<void> Function({required bool privacyAccepted}) onReady,
  }) async {
    final version = bundledPrivacyPolicy.version.toString();
    String? accepted;
    try {
      accepted = await _preferences.read(_acceptedPrivacyVersionKey);
    } on Object catch (error, stack) {
      _recordFailure(error, stack);
      // 无法确认版本时仍要求用户同意。
    }
    if (_isDisposed()) return;
    if (accepted == version) {
      await _retryIfNeeded();
      final consentReady = await _syncAppServiceConsentIfUndecided();
      if (_isDisposed()) return;
      if (consentReady) {
        _allowPrivacy();
        unawaited(attempt(force: true));
        unawaited(
          _onRefreshBootstrap?.call(force: true) ?? Future<void>.value(),
        );
        await onReady(privacyAccepted: true);
        return;
      }
    }
    if (!await shouldPromptAtStartup()) {
      if (!_isDisposed()) await onReady(privacyAccepted: false);
      return;
    }
    await WidgetsBinding.instance.endOfFrame;
    final context = _navigatorKey.currentContext;
    var consented = false;
    if (!_isDisposed() && context != null && context.mounted) {
      consented = await uiShowPrivacyAgreement(
        context,
        appServiceAvailable: appServiceAvailable,
        onAgree: acceptPrivacy,
      );
    }
    if (_isDisposed()) return;
    await onReady(privacyAccepted: consented || _privacyAccepted);
  }

  void _allowPrivacy() {
    final service = _appService;
    if (service is HostPrivacyAppServiceBackend) {
      try {
        (service as HostPrivacyAppServiceBackend).allowHostPrivacy();
      } on Object catch (error, stack) {
        _recordFailure(error, stack);
      }
    }
    _privacyAccepted = true;
    onPrivacyAccepted?.call();
    _onChanged();
  }

  /// 仅当服务处于 `unasked` 时静默对齐既有本地同意；若服务要求重新同意
  /// (`reconsentRequired`)，返回 `false` 以强制弹窗征求用户再次确认。
  Future<bool> _syncAppServiceConsentIfUndecided() async {
    final service = _appService;
    if (service == null || _isDisposed()) return true;
    try {
      final current = await service.appServiceState();
      if (_isDisposed() || !current.available) return true;
      if (current.consent == AppServiceConsent.reconsentRequired) {
        _onViewUpdated?.call(current);
        return false;
      }
      if (current.consent == AppServiceConsent.unasked) {
        final agreed = await service.agreeAppService();
        if (!_isDisposed()) _onViewUpdated?.call(agreed);
      } else {
        _onViewUpdated?.call(current);
      }
    } on Object catch (error, stack) {
      _recordFailure(error, stack);
      // 应用服务存储暂不可用时不阻塞宿主启动。
    }
    return true;
  }

  Future<void> acceptPrivacy() async {
    if (_privacyAccepted) return;
    await _retryIfNeeded();
    await _preferences.write(
      _acceptedPrivacyVersionKey,
      bundledPrivacyPolicy.version.toString(),
    );
    if (_isDisposed()) return;
    try {
      final service = _appService;
      if (service != null) {
        final current = await service.appServiceState();
        if (_isDisposed()) return;
        if (current.available) {
          final agreed = await service.agreeAppService();
          if (_isDisposed()) return;
          _onViewUpdated?.call(agreed);
        }
      }
    } on Object catch (error, stack) {
      _recordFailure(error, stack);
    }
    if (_isDisposed()) return;
    _allowPrivacy();
    unawaited(attempt(force: true));
    unawaited(_onRefreshBootstrap?.call(force: true) ?? Future<void>.value());
  }

  void dispose() {
    _timer?.cancel();
  }
}
