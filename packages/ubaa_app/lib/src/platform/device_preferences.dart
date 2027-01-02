import 'package:flutter/foundation.dart' show debugPrint;
import 'dart:io';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

/// 仅普通 UI 偏好；密码、会话与业务内容不进入此端口。
abstract interface class PreferenceValues {
  Future<Set<String>> keys();
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> remove(String key);
}

/// 合成宿主使用的普通偏好端口。
final class MemoryPreferenceValues implements PreferenceValues {
  final _values = <String, String>{};
  @override
  Future<Set<String>> keys() async => _values.keys.toSet();
  @override
  Future<String?> read(String key) async => _values[key];
  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> remove(String key) async {
    _values.remove(key);
  }
}

final class PluginPreferenceValues implements PreferenceValues {
  PluginPreferenceValues({bool? isOhos})
    : _isOhos = isOhos ?? Platform.operatingSystem == 'ohos';
  final bool _isOhos;
  SharedPreferencesAsync? _async;
  SharedPreferencesAsync get _store => _async ??= SharedPreferencesAsync();
  @override
  Future<Set<String>> keys() async {
    if (!_isOhos) return _store.getKeys();
    final all = await SharedPreferencesStorePlatform.instance
        .getAllWithParameters(
          GetAllParameters(filter: PreferencesFilter(prefix: '')),
        );
    return all.keys.toSet();
  }

  // OHOS 社区插件实现标准 StorePlatform；直接调用避免旧门面的单例缓存。
  @override
  Future<String?> read(String key) async {
    if (!_isOhos) return _store.getString(key);
    final values = await SharedPreferencesStorePlatform.instance
        .getAllWithParameters(
          GetAllParameters(
            filter: PreferencesFilter(prefix: '', allowList: {key}),
          ),
        );
    return values[key] as String?;
  }

  @override
  Future<void> write(String key, String value) async {
    if (!_isOhos) return _store.setString(key, value);
    if (!await SharedPreferencesStorePlatform.instance.setValue(
      'String',
      key,
      value,
    )) {
      throw StateError('偏好保存失败');
    }
  }

  @override
  Future<void> remove(String key) async {
    if (!_isOhos) return _store.remove(key);
    if (!await SharedPreferencesStorePlatform.instance.remove(key)) {
      throw StateError('偏好清除失败');
    }
  }
}

/// 外观设置与冷启动投影存储。
///
/// `theme` 属于设备级设置（默认不随账号同步，可在同步中心显式开启）；
/// `accent` 支持账号级存储并回写冷启动投影（未登录回退默认）。
final class DevicePreferences {
  DevicePreferences({PreferenceValues? values})
    : _values = values ?? PluginPreferenceValues();
  final PreferenceValues _values;
  static const _key = 'flutter.ubaa.preferences.theme';
  static const _accentKey = 'flutter.ubaa.preferences.accent';
  static const _calendarOwnerKey =
      'flutter.ubaa.preferences.system_calendar_owner';
  static const _modes = {'system', 'light', 'dark'};
  // 平台层不认识具体预设，只校验标识形状；未知预设由界面回落默认。
  static final _accentName = RegExp(r'^[a-z]{1,32}$');
  Future<void> _tail = Future.value();
  Future<String> read() async {
    try {
      final value = await _values.read(_key);
      return _modes.contains(value) ? value! : 'system';
    } on Exception catch (error) {
      debugPrint('theme read failed: ${error.runtimeType}');
      return 'system';
    }
  }

  Future<void> write(String mode) {
    if (!_modes.contains(mode)) return Future.error(ArgumentError('未知主题'));
    return _enqueue(_key, mode);
  }

  /// 保存的主题色标识；缺失、损坏或读取失败时为 null。
  Future<String?> readAccent() async {
    try {
      final value = await _values.read(_accentKey);
      return value != null && _accentName.hasMatch(value) ? value : null;
    } on Exception catch (error) {
      debugPrint('accent read failed: ${error.runtimeType}');
      return null;
    }
  }

  Future<void> writeAccent(String name) {
    if (!_accentName.hasMatch(name)) {
      return Future.error(ArgumentError('未知主题色'));
    }

    return _enqueue(_accentKey, name);
  }

  /// 当前托管系统日历归属账号 ID；未记录或读取失败时为 null。
  Future<String?> readCalendarOwnerAccountId() async {
    try {
      final value = await _values.read(_calendarOwnerKey);
      final trimmed = value?.trim();
      return trimmed != null && trimmed.isNotEmpty ? trimmed : null;
    } on Exception catch (error) {
      debugPrint('calendar owner read failed: ${error.runtimeType}');
      return null;
    }
  }

  Future<void> writeCalendarOwnerAccountId(String accountId) {
    final trimmed = accountId.trim();
    if (trimmed.isEmpty) return clearCalendarOwnerAccountId();
    return _enqueue(_calendarOwnerKey, trimmed);
  }

  Future<void> clearCalendarOwnerAccountId() => _clearKey(_calendarOwnerKey);

  Future<void> _clearKey(String key) {
    final next = _tail.then((_) => _values.remove(key));
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<void> clearMirror({bool clearCalendarOwner = false}) async {
    await _clearKey(_accentKey);
    await _clearKey('flutter.ubaa.preferences.adjust_midnight_deadline');
    if (clearCalendarOwner) {
      await _clearKey(_calendarOwnerKey);
    }
  }

  Future<void> _enqueue(String key, String value) {
    final next = _tail.then((_) => _values.write(key, value));
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }
}
