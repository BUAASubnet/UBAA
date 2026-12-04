import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

const _acceptedPrivacyVersionKey =
    'flutter.ubaa.preferences.accepted_privacy_version';

/// 宿主应用服务定期同步、隐私协议状态与恢复入口协调器。
final class HostAppServiceSync {
  HostAppServiceSync({
    required AppController controller,
    required PreferenceValues preferences,
    required GlobalKey<NavigatorState> navigatorKey,
    required MaterialTransactionRecovery? materialRecovery,
    required bool Function() isDisposed,
    required bool Function() isBackgrounded,
    required VoidCallback onChanged,
  }) : _controller = controller,
       _preferences = preferences,
       _navigatorKey = navigatorKey,
       _materialRecovery = materialRecovery,
       _isDisposed = isDisposed,
       _isBackgrounded = isBackgrounded,
       _onChanged = onChanged;

  // 宿主只定期检查，Core 按持久化的实际尝试时间限制六小时间隔。
  static const _interval = Duration(minutes: 30);

  final AppController _controller;
  final PreferenceValues _preferences;
  final GlobalKey<NavigatorState> _navigatorKey;
  final MaterialTransactionRecovery? _materialRecovery;
  final bool Function() _isDisposed;
  final bool Function() _isBackgrounded;
  final VoidCallback _onChanged;

  Timer? _timer;
  bool _busy = false;
  bool _privacyAccepted = false;

  bool get privacyAccepted => _privacyAccepted;

  void startPeriodic() {
    // 首次读取可能暂时失败，定时检查仍需恢复待上传和待删除任务。
    _timer ??= Timer.periodic(_interval, (_) {
      if (_isBackgrounded()) return;
      unawaited(attempt(force: false));
      unawaited(_controller.refreshAppBootstrap());
    });
  }

  Future<void> attempt({required bool force, bool startup = false}) async {
    if (_isDisposed() || _busy) return;
    _busy = true;
    try {
      await _controller.refreshAppService();
      if (_isDisposed() || !_controller.appService.available) return;
      if (startup) await _controller.recordAppStarted();
      if (_isDisposed()) return;
      await _controller.uploadAppService(force: force);
    } on Object {
      // 统计服务失败不影响启动、前台恢复或业务输出。
    } finally {
      _busy = false;
    }
  }

  Future<void> initialize() async {
    final version = bundledPrivacyPolicy.version.toString();
    String? accepted;
    try {
      accepted = await _preferences.read(_acceptedPrivacyVersionKey);
    } on Object {
      // 无法确认版本时仍要求用户同意。
    }
    if (_isDisposed()) return;
    if (accepted == version) _allowPrivacy();
    unawaited(attempt(force: true, startup: true));
    unawaited(_controller.refreshAppBootstrap(force: true));
    await _controller.initialize(
      materialRecovery: _materialRecovery,
      requestPrivacyAgreement: () async {
        final view = await _controller.refreshAppService();
        await WidgetsBinding.instance.endOfFrame;
        final context = _navigatorKey.currentContext;
        if (_isDisposed() || context == null) return false;
        return uiShowPrivacyAgreement(
          context,
          appServiceAvailable: view.available,
          onAgree: acceptPrivacy,
        );
      },
    );
  }

  void _allowPrivacy() {
    _controller.allowHostPrivacy();
    _privacyAccepted = true;
    _onChanged();
  }

  Future<void> acceptPrivacy() async {
    if (_privacyAccepted) return;
    await _preferences.write(
      _acceptedPrivacyVersionKey,
      bundledPrivacyPolicy.version.toString(),
    );
    if (_isDisposed()) return;
    final view = await _controller.refreshAppService();
    if (_isDisposed()) return;
    if (view.available && view.consent != AppServiceConsent.basic) {
      final state = await _controller.agreePrivacyPolicy();
      if (_isDisposed()) return;
      if (state.consent == AppServiceConsent.agreed &&
          state.telemetryAllowed &&
          !state.telemetryEnabled) {
        await _controller.setProductTelemetryEnabled(true);
      }
    }
    if (_isDisposed()) return;
    _allowPrivacy();
    if (!view.available || view.consent == AppServiceConsent.basic) return;
    unawaited(attempt(force: true, startup: true));
    unawaited(_controller.refreshAppBootstrap(force: true));
  }

  void dispose() {
    _timer?.cancel();
  }
}
