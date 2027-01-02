import 'dart:io';

import 'package:flutter/services.dart';
import 'package:ubaa_app/domain.dart';

/// 统一应用启动深链通道（`cn.edu.buaa.ubaa/app-launch`），同时承载桌面小组件与通知点击跳转。
final class AppLaunchChannel {
  static const _channel = MethodChannel('cn.edu.buaa.ubaa/app-launch');
  void listen(Future<void> Function(String) launch) {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'launch') throw MissingPluginException();
      if (call.arguments case final String raw) await launch(raw);
    });
  }

  Future<String?> take() => _channel.invokeMethod<String>('take');
  void dispose() => _channel.setMethodCallHandler(null);
}

abstract interface class ScheduleWidgetGateway {
  /// 原生端立即更换发布代次；换账号时同步撤销旧投影。
  Future<String> begin(String? owner);
  Future<void> publish(String scope, ScheduleWidgetSnapshot snapshot);
}

/// Android 与 iOS 原生组件共用的发布协议：同一 MethodChannel 上的
/// `begin`/`publish` 两个方法，快照 JSON 合同一致。
final class MethodChannelScheduleWidgetGateway
    implements ScheduleWidgetGateway {
  const MethodChannelScheduleWidgetGateway();
  static const _channel = MethodChannel('cn.edu.buaa.ubaa/schedule-widgets');
  @override
  Future<String> begin(String? owner) async {
    final value = await _channel.invokeMethod<String>('begin', {
      'owner': owner,
    });
    if (value == null || value.isEmpty)
      throw PlatformException(code: 'widget_unavailable');
    return value;
  }

  @override
  Future<void> publish(String scope, ScheduleWidgetSnapshot snapshot) =>
      _channel.invokeMethod<void>('publish', {
        'scope': scope,
        'snapshot': snapshot.toJson(),
      });
}

final class AndroidScheduleWidgetGateway
    extends MethodChannelScheduleWidgetGateway {
  const AndroidScheduleWidgetGateway();
}

final class IOSScheduleWidgetGateway
    extends MethodChannelScheduleWidgetGateway {
  const IOSScheduleWidgetGateway();
}

final class OhosScheduleWidgetGateway
    extends MethodChannelScheduleWidgetGateway {
  const OhosScheduleWidgetGateway();
}

/// 当前平台的桌面卡片发布网关；不支持桌面卡片的平台返回 null。
ScheduleWidgetGateway? platformScheduleWidgetGateway([String? os]) =>
    switch (os ?? Platform.operatingSystem) {
      'ios' => const IOSScheduleWidgetGateway(),
      'android' => const AndroidScheduleWidgetGateway(),
      'ohos' => const OhosScheduleWidgetGateway(),
      _ => null,
    };

/// 当前平台的统一深链启动通道；不支持移动深链启动的平台返回 null。
AppLaunchChannel? platformAppLaunchChannel([String? os]) =>
    const {'ios', 'android', 'ohos'}.contains(os ?? Platform.operatingSystem)
    ? AppLaunchChannel()
    : null;
