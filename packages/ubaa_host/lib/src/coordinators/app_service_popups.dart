import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

/// 宿主应用服务设置页控件与更新/公告弹窗协调器。
final class HostAppServicePopups {
  HostAppServicePopups({
    required PreferenceValues preferences,
    required GlobalKey<ScaffoldMessengerState> messengerKey,
    required Future<bool> Function(Uri url) openExternalUrl,
    required bool Function() isDisposed,
    required bool Function() isBackgrounded,
    dynamic appService,
  }) : _preferences = preferences,
       _messengerKey = messengerKey,
       _openExternalUrl = openExternalUrl,
       _isDisposed = isDisposed,
       _isBackgrounded = isBackgrounded,
       _appService = appService {
    unawaited(_loadUpdateReminder());
  }

  static const _updateReminderKey = 'flutter.ubaa.update_reminder';

  final PreferenceValues _preferences;
  final GlobalKey<ScaffoldMessengerState> _messengerKey;
  final Future<bool> Function(Uri url) _openExternalUrl;
  final bool Function() _isDisposed;
  final bool Function() _isBackgrounded;
  final dynamic _appService;

  bool _updateReminderLoaded = false;
  String? _snoozedUpdateVersion;
  DateTime? _updateReminderAt;
  Timer? _updateReminderTimer;

  AppServiceControls? get controls => null;

  AppServiceNotices? get notices => null;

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

  Future<void> _loadUpdateReminder() async {
    try {
      final saved = await _preferences.read(_updateReminderKey);
      final parts = saved?.split('\n');
      if (parts != null && parts.length == 2) {
        _snoozedUpdateVersion = parts[0];
        _updateReminderAt = DateTime.tryParse(parts[1]);
      }
    } on Object {
      // 忽略损坏的更新提醒时间戳。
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

  void sync() {
    if (_isDisposed() || !_updateReminderLoaded || _isBackgrounded()) return;
    if (_snoozedUpdateVersion != null && _appService == null) return;
  }

  void dispose() {
    _updateReminderTimer?.cancel();
  }
}
