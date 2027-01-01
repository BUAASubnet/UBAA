import 'package:flutter/foundation.dart' show debugPrint;
import 'preferences.dart';

/// 按账号隔离地点编号，白名单由 UI 组合根提供；首页快捷入口独立键存储。
final class PlacePreferenceStore
    implements AccountScopedStore, AccountPreferenceMigration {
  PlacePreferenceStore({
    required String scope,
    required Set<String> allowedKeys,
    PreferenceValues? values,
  }) : _allowed = Set.unmodifiable(allowedKeys),
       _store = AccountPreferences<Map<String, String>>(
         scope: scope,
         kind: 'places',
         values: values,
         decode: (value) => _decodeFaultTolerant(value, allowedKeys),
         encode: (value) => value,
       ),
       _shortcuts = AccountPreferences<String>(
         scope: scope,
         kind: 'home_shortcuts',
         values: values,
         decode: (value) {
           if (value is! String) throw const FormatException();
           return value;
         },
         encode: (value) => value,
       );

  static const _shortcutsKey = 'home.shortcuts';
  final Set<String> _allowed;
  final AccountPreferences<Map<String, String>> _store;
  final AccountPreferences<String> _shortcuts;

  static Map<String, String> _decodeFaultTolerant(
    Object? value,
    Set<String> allowed,
  ) {
    if (value is! Map<String, dynamic>) return const {};
    // 单键容错：忽略未知或损坏字段，不丢失其余合法偏好。
    final clean = <String, String>{};
    value.forEach((key, entry) {
      if (allowed.contains(key) && entry is String) {
        clean[key] = entry;
      }
    });
    return Map<String, String>.unmodifiable(clean);
  }

  @override
  Future<bool> migrateAccount(String previous, String current) async {
    final movedPlaces = await _store.migrateAccount(
      previous,
      current,
      merge: _mergeMissingPlaces,
    );
    final movedShortcuts = await _shortcuts.migrateAccount(previous, current);
    return movedPlaces || movedShortcuts;
  }

  static Map<String, String>? _mergeMissingPlaces(
    Map<String, String> old,
    Map<String, String> existing,
  ) {
    // 规范键已经保存所有地点时，只需清理旧键。
    if (old.keys.every(existing.containsKey)) return null;
    return Map.unmodifiable({...old, ...existing});
  }

  Future<Map<String, String>> read(String account) async {
    Map<String, String> places = const {};
    try {
      places = await _store.read(account) ?? const {};
    } on Exception catch (error) {
      debugPrint('place preferences read failed: ${error.runtimeType}');
    }
    String? shortcuts;
    try {
      shortcuts = await _shortcuts.read(account);
    } on Exception catch (error) {
      debugPrint('home shortcuts read failed: ${error.runtimeType}');
    }
    final legacyShortcuts = places[_shortcutsKey];
    final effectiveShortcuts = shortcuts ?? legacyShortcuts;
    if (effectiveShortcuts == null) return places;
    if (places[_shortcutsKey] == effectiveShortcuts) return places;
    return Map<String, String>.unmodifiable({
      ...places,
      _shortcutsKey: effectiveShortcuts,
    });
  }

  Future<void> write(String account, Map<String, String> value) async {
    if (value.keys.any((key) => !_allowed.contains(key))) {
      throw ArgumentError('未登记的地点偏好');
    }
    final nextPlaces = Map<String, String>.of(value);
    final shortcuts = nextPlaces.remove(_shortcutsKey);
    await _store.write(account, Map<String, String>.unmodifiable(nextPlaces));
    if (shortcuts != null) {
      await _shortcuts.replace(account, shortcuts);
    } else if (_allowed.contains(_shortcutsKey)) {
      await _shortcuts.clear(account);
    }
  }

  Future<void> writePlace(String account, String key, String value) =>
      mergePlaces(account, {key: value});

  Future<void> mergePlaces(String account, Map<String, String> changes) async {
    if (changes.keys.any((key) => !_allowed.contains(key))) {
      throw ArgumentError('未登记的地点偏好');
    }
    final edits = Map<String, String>.of(changes);
    final shortcuts = edits.remove(_shortcutsKey);
    if (shortcuts != null) {
      await _shortcuts.replace(account, shortcuts);
    }
    if (edits.isNotEmpty || shortcuts != null) {
      await _store.update(account, (current) {
        final merged = <String, String>{...?current, ...edits};
        if (shortcuts != null) merged.remove(_shortcutsKey);
        return Map<String, String>.unmodifiable(merged);
      });
    }
  }

  @override
  Future<void> clearAccount(String account) async {
    await _store.clear(account);
    await _shortcuts.clear(account);
  }
}

/// 外观设置与冷启动投影存储。
///
/// `theme` 属于设备级设置（默认不随账号同步，可在同步中心显式开启）；
/// `accent` 与 `adjust_midnight_deadline` 支持账号级存储并回写冷启动投影（未登录回退默认）。
final class ThemePreferenceStore {
  ThemePreferenceStore({PreferenceValues? values})
    : _values = values ?? PluginPreferenceValues();
  final PreferenceValues _values;
  static const _key = 'flutter.ubaa.preferences.theme';
  static const _accentKey = 'flutter.ubaa.preferences.accent';
  static const _adjustMidnightDeadlineKey =
      'flutter.ubaa.preferences.adjust_midnight_deadline';
  static String _accountAccentKey(String accountId) =>
      'flutter.ubaa.preferences.v2.accent.$accountId';
  static String _accountMidnightKey(String accountId) =>
      'flutter.ubaa.preferences.v2.adjust_midnight_deadline.$accountId';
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
  Future<String?> readAccent({String? accountId}) async {
    try {
      if (accountId != null && accountId.isNotEmpty) {
        final scoped = await _values.read(_accountAccentKey(accountId));
        if (scoped != null && _accentName.hasMatch(scoped)) return scoped;
      }
      final value = await _values.read(_accentKey);
      return value != null && _accentName.hasMatch(value) ? value : null;
    } on Exception catch (error) {
      debugPrint('accent read failed: ${error.runtimeType}');
      return null;
    }
  }

  Future<void> writeAccent(String name, {String? accountId}) async {
    if (!_accentName.hasMatch(name)) {
      return Future.error(ArgumentError('未知主题色'));
    }
    if (accountId != null && accountId.isNotEmpty) {
      await _enqueue(_accountAccentKey(accountId), name);
    }
    return _enqueue(_accentKey, name);
  }

  /// 是否将 00:00 截止时间按前一天 23:59 显示；缺失或异常时默认关闭。
  Future<bool> readAdjustMidnightDeadline({String? accountId}) async {
    try {
      if (accountId != null && accountId.isNotEmpty) {
        final scoped = await _values.read(_accountMidnightKey(accountId));
        if (scoped == 'true' || scoped == 'false') return scoped == 'true';
      }
      return await _values.read(_adjustMidnightDeadlineKey) == 'true';
    } on Exception catch (error) {
      debugPrint('adjustMidnightDeadline read failed: ${error.runtimeType}');
      return false;
    }
  }

  Future<void> writeAdjustMidnightDeadline(
    bool value, {
    String? accountId,
  }) async {
    final encoded = value ? 'true' : 'false';
    if (accountId != null && accountId.isNotEmpty) {
      await _enqueue(_accountMidnightKey(accountId), encoded);
    }
    return _enqueue(_adjustMidnightDeadlineKey, encoded);
  }

  Future<void> _clearKey(String key) {
    final next = _tail.then((_) => _values.remove(key));
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  /// 账号退出或切换时移除账号级外观覆盖，并将冷启动镜像回退为默认值。
  Future<void> clearAccount(String accountId) async {
    if (accountId.isEmpty) return;
    await _clearKey(_accountAccentKey(accountId));
    await _clearKey(_accountMidnightKey(accountId));
    await _clearKey(_accentKey);
    await _clearKey(_adjustMidnightDeadlineKey);
  }

  Future<void> _enqueue(String key, String value) {
    final next = _tail.then((_) => _values.write(key, value));
    _tail = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }
}
