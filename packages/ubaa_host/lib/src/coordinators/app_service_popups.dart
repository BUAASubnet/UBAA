import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

/// 宿主应用服务的更新提示、公告弹窗与设置页隐私/遥测控件协调器。
///
/// 控制器操作不抛错，返回 Core 实际保存的状态；这里把“没有达到预期状态”
/// 转成异常，让界面提示重试，而不是把选择当作已经生效。
final class HostAppServicePopups {
  HostAppServicePopups({
    required AppController controller,
    required PreferenceValues preferences,
    required GlobalKey<NavigatorState> navigatorKey,
    required GlobalKey<ScaffoldMessengerState> messengerKey,
    required Future<bool> Function(Uri url) openExternalUrl,
    required bool Function() isDisposed,
    required bool Function() isBackgrounded,
  }) : _controller = controller,
       _preferences = preferences,
       _navigatorKey = navigatorKey,
       _messengerKey = messengerKey,
       _openExternalUrl = openExternalUrl,
       _isDisposed = isDisposed,
       _isBackgrounded = isBackgrounded {
    _controller.addListener(sync);
    unawaited(_loadUpdateReminder());
    _updatePromptSubscription = _controller.updatePromptRequests.listen(
      (_) => unawaited(_showUpdatePrompt()),
    );
  }

  static const _updateReminderKey = 'flutter.ubaa.update_reminder';

  final AppController _controller;
  final PreferenceValues _preferences;
  final GlobalKey<NavigatorState> _navigatorKey;
  final GlobalKey<ScaffoldMessengerState> _messengerKey;
  final Future<bool> Function(Uri url) _openExternalUrl;
  final bool Function() _isDisposed;
  final bool Function() _isBackgrounded;

  StreamSubscription<void>? _updatePromptSubscription;
  bool _updatePromptOpen = false;
  bool _appServicePopupOpen = false;
  bool _updateReminderLoaded = false;
  String? _snoozedUpdateVersion;
  DateTime? _updateReminderAt;
  Timer? _updateReminderTimer;

  Future<void> _agreePrivacy() async {
    final view = await _controller.agreePrivacyPolicy();
    if (view.consent != AppServiceConsent.agreed) {
      throw StateError('同意未保存');
    }
  }

  Future<void> _declinePrivacy() async {
    final view = await _controller.declinePrivacyPolicy();
    if (view.consent != AppServiceConsent.basic) {
      throw StateError('选择未保存');
    }
  }

  Future<void> _setProductTelemetry(bool enabled) async {
    final view = await _controller.setProductTelemetryEnabled(enabled);
    if (view.telemetryEnabled != enabled) throw StateError('开关未保存');
  }

  AppServiceControls? get controls {
    final view = _controller.appService;
    if (!view.available) return null;
    return AppServiceControls(
      view: view,
      policy: _controller.privacyPolicy,
      onAgree: _agreePrivacy,
      onDecline: _declinePrivacy,
      onTelemetryChanged: _setProductTelemetry,
    );
  }

  AppServiceNotices? get notices {
    final update = _controller.appUpdate;
    if (update == null || !update.gateActive) return null;
    return AppServiceNotices(
      update: update,
      onOpenUrl: openUrl,
      onDismissUpdate: _controller.dismissUpdateAvailable,
      onDismissAnnouncement: _controller.markAnnouncementRead,
    );
  }

  Future<void> openUrl(Uri url) async {
    var opened = false;
    try {
      opened = await _openExternalUrl(url);
    } on Object {
      opened = false;
    }
    if (opened || _isDisposed()) return;
    if (_messengerKey.currentState case final messenger?) {
      UbaaFeedback.showOn(
        messenger,
        '未能打开浏览器，请稍后重试',
        kind: UbaaFeedbackKind.error,
      );
    }
  }

  /// 用户主动访问学校被门控拒绝时提示更新；自动任务不会发出这个信号。
  Future<void> _showUpdatePrompt() async {
    if (_isDisposed() || _updatePromptOpen || _appServicePopupOpen) return;
    _updatePromptOpen = true;
    try {
      // 链接与门控以共享存储为准，另一进程可能刚刚刷新过配置。
      await _controller.refreshAppService();
      final context = _navigatorKey.currentContext;
      if (_isDisposed() || context == null || !context.mounted) return;
      final url = _controller.appUpdate?.url;
      final update = await uiShowUpdateRequired(
        context,
        canUpdate: url != null,
      );
      if (update && url != null) await openUrl(url);
    } finally {
      _updatePromptOpen = false;
      sync();
    }
  }

  Future<void> _loadUpdateReminder() async {
    try {
      final saved = await _preferences.read(_updateReminderKey);
      final parts = saved?.split('\n');
      if (parts != null && parts.length == 2) {
        _snoozedUpdateVersion = parts[0];
        _updateReminderAt = DateTime.tryParse(parts[1]);
      }
    } on Object {
      // 普通偏好读取失败时仍允许显示更新提示。
    }
    if (_isDisposed()) return;
    _updateReminderLoaded = true;
    _scheduleUpdateReminder();
    sync();
  }

  void _scheduleUpdateReminder() {
    _updateReminderTimer?.cancel();
    final at = _updateReminderAt;
    if (_isDisposed() || at == null || !DateTime.now().isBefore(at)) return;
    _updateReminderTimer = Timer(at.difference(DateTime.now()), sync);
  }

  Future<void> _snoozeUpdate(String version) async {
    _snoozedUpdateVersion = version;
    _updateReminderAt = DateTime.now().add(const Duration(hours: 1));
    _scheduleUpdateReminder();
    try {
      await _preferences.write(
        _updateReminderKey,
        '$version\n${_updateReminderAt!.toIso8601String()}',
      );
    } on Object {
      // 保存失败时，本次运行仍保持一小时的提醒间隔。
    }
  }

  /// 新版本优先，公告逐条显示，更新关闭后一小时再提醒，公告确认后保存已读状态。
  void sync() {
    if (_isDisposed() ||
        !_updateReminderLoaded ||
        _isBackgrounded() ||
        _appServicePopupOpen ||
        _updatePromptOpen) {
      return;
    }
    final update = _controller.appUpdate;
    final version = update?.latestVersion;
    final showUpdate =
        update != null &&
        !update.gateActive &&
        update.status == AppUpdateStatus.updateAvailable &&
        version != null &&
        !(version == _snoozedUpdateVersion &&
            _updateReminderAt != null &&
            DateTime.now().isBefore(_updateReminderAt!));
    final next = _controller.pendingAnnouncements.firstOrNull;
    if (!showUpdate && next == null) return;
    _appServicePopupOpen = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      var continueQueue = false;
      try {
        final context = _navigatorKey.currentContext;
        if (_isDisposed() || context == null || !context.mounted) return;
        if (showUpdate) {
          final current = _controller.appUpdate;
          if (current?.latestVersion != version ||
              current?.status != AppUpdateStatus.updateAvailable ||
              current!.gateActive) {
            continueQueue = true;
            return;
          }
          final go = await uiShowReleaseNotes(
            context,
            version: version,
            notes: current.releaseNotes,
            canUpdate: current.url != null,
          );
          if (_isDisposed()) return;
          await _snoozeUpdate(version);
          if (go && current.url != null) await openUrl(current.url!);
          continueQueue = true;
        } else if (next != null) {
          // 帧间状态可能已经变化，只显示仍然未读且有效的公告。
          if (!_controller.pendingAnnouncements.any((a) => a.id == next.id)) {
            continueQueue = true;
            return;
          }
          final link = next.linkUrl;
          final confirmed = await uiShowAnnouncement(
            context,
            next,
            onOpenLink: link == null ? null : () => unawaited(openUrl(link)),
          );
          if (confirmed && !_isDisposed()) {
            await _controller.markAnnouncementRead(next.id);
            continueQueue = !_controller.pendingAnnouncements.any(
              (a) => a.id == next.id,
            );
          }
        }
      } finally {
        _appServicePopupOpen = false;
        if (!_isDisposed() && continueQueue) sync();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void dispose() {
    _updateReminderTimer?.cancel();
    _controller.removeListener(sync);
    unawaited(_updatePromptSubscription?.cancel());
  }
}
