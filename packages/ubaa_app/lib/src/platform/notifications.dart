import 'dart:io';

import 'package:flutter/services.dart';
import 'package:ubaa_app/domain.dart';

/// 移动端原生通知能力网关；桌面端不支持本地定时/后台通知，返回 null。
abstract interface class NotificationGateway {
  Future<NotificationCapabilities> getCapabilities();
  Future<bool> requestPermission();
  Future<void> syncLocalReminders({
    required String accountId,
    required bool hideDetailsOnLockScreen,
    required List<LocalReminderPayload> items,
  });
  Future<void> showImmediate({
    required LocalReminderPayload item,
    required bool hideDetailsOnLockScreen,
  });
  Future<void> cancelAll();
  Future<bool> syncBackgroundGrant({
    required String accountId,
    required String configDir,
    required String grantJson,
    required bool enabled,
    required int intervalMinutes,
  });
  Future<void> revokeBackgroundGrant({
    required String accountId,
    required String configDir,
    bool clearForeignActive = false,
  });
}

/// 三端统一通知插件通道实现（`cn.edu.buaa.ubaa/notifications`）。
final class MethodChannelNotificationGateway implements NotificationGateway {
  const MethodChannelNotificationGateway([MethodChannel? channel])
    : _channel = channel ?? _defaultChannel;

  static const _defaultChannel = MethodChannel(
    'cn.edu.buaa.ubaa/notifications',
  );
  final MethodChannel _channel;

  @override
  Future<NotificationCapabilities> getCapabilities() async {
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'getCapabilities',
      );
      return NotificationCapabilities.fromMap(raw);
    } on MissingPluginException {
      return NotificationCapabilities.unsupported;
    }
  }

  @override
  Future<bool> requestPermission() async {
    try {
      return await _channel.invokeMethod<bool>('requestPermission') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<void> syncLocalReminders({
    required String accountId,
    required bool hideDetailsOnLockScreen,
    required List<LocalReminderPayload> items,
  }) async {
    try {
      await _channel.invokeMethod<void>('syncLocalReminders', {
        'accountId': accountId,
        'hideDetailsOnLockScreen': hideDetailsOnLockScreen,
        'items': [for (final item in items) item.toWireMap()],
      });
    } on MissingPluginException {
      // 桌面端或未注册通道时静默降级。
    }
  }

  @override
  Future<void> showImmediate({
    required LocalReminderPayload item,
    required bool hideDetailsOnLockScreen,
  }) async {
    try {
      await _channel.invokeMethod<void>('showImmediate', {
        ...item.toWireMap(),
        'hideDetailsOnLockScreen': hideDetailsOnLockScreen,
      });
    } on MissingPluginException {
      // 桌面端或未注册通道时静默降级。
    }
  }

  @override
  Future<void> cancelAll() async {
    try {
      await _channel.invokeMethod<void>('cancelAll');
    } on MissingPluginException {
      // 桌面端或未注册通道时静默降级。
    }
  }

  @override
  Future<bool> syncBackgroundGrant({
    required String accountId,
    required String configDir,
    required String grantJson,
    required bool enabled,
    required int intervalMinutes,
  }) async {
    try {
      final result = await _channel
          .invokeMethod<Object?>('syncBackgroundGrant', {
            'accountId': accountId,
            'configDir': configDir,
            'grantJson': grantJson,
            'enabled': enabled,
            'intervalMinutes': intervalMinutes,
          });
      if (result is bool) return result;
      if (result is Map) return result['scheduled'] == true;
      return true;
    } on MissingPluginException {
      // 桌面端或未注册通道时静默降级。
      return false;
    }
  }

  @override
  Future<void> revokeBackgroundGrant({
    required String accountId,
    required String configDir,
    bool clearForeignActive = false,
  }) async {
    try {
      await _channel.invokeMethod<void>('revokeBackgroundGrant', {
        'accountId': accountId,
        'configDir': configDir,
        'clearForeignActive': clearForeignActive,
      });
    } on MissingPluginException {
      // 桌面端或未注册通道时静默降级。
    }
  }
}

/// 当前移动平台的通知网关；桌面端（macOS / Linux / Windows）返回 null，零回归。
NotificationGateway? platformNotificationGateway([String? os]) =>
    const {'ios', 'android', 'ohos'}.contains(os ?? Platform.operatingSystem)
    ? const MethodChannelNotificationGateway()
    : null;

/// 各平台单次排期允许挂起的本地提醒上限（防止触碰系统待发队列配额）。
int notificationPlatformPendingLimit([String? os]) =>
    switch (os ?? Platform.operatingSystem) {
      'ohos' => 30,
      'ios' => 64,
      'android' => 64,
      _ => 64,
    };
