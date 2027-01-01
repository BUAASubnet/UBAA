import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ui.dart';
import '../../services/cloud_sync.dart' show CloudSyncService;

final _resolvedStartupAppearances = Expando<Object>();

/// 记录诊断对象对应的启动外观已在首帧前解析完成。
void markStartupAppearanceResolved(Object diagnostics) {
  _resolvedStartupAppearances[diagnostics] = Object();
}

/// 诊断对象对应的启动外观是否已在首帧前解析完成。
bool isStartupAppearanceResolved(Object diagnostics) =>
    _resolvedStartupAppearances[diagnostics] != null;

/// 宿主主题模式、主题色与展示偏好状态及持久化协调器。
final class HostAppearance {
  HostAppearance({
    required ThemeMode initialThemeMode,
    required UbaaAccent initialAccent,
    bool initialAdjustMidnightDeadline = false,
    required NativeThemeSync nativeTheme,
    required bool Function() isDisposed,
    required VoidCallback onChanged,
  }) : _themeMode = initialThemeMode,
       _accent = initialAccent,
       _adjustMidnightDeadline = initialAdjustMidnightDeadline,
       _nativeTheme = nativeTheme,
       _isDisposed = isDisposed,
       _onChanged = onChanged;

  final NativeThemeSync _nativeTheme;
  final bool Function() _isDisposed;
  final VoidCallback _onChanged;

  late DevicePreferences _themeStore;
  LocalAccountStore? _accounts;
  CloudSyncService? _cloudSync;
  int _themeRevision = 0;
  ThemeMode _themeMode;
  int _accentRevision = 0;
  UbaaAccent _accent;
  int _midnightRevision = 0;
  bool _adjustMidnightDeadline;

  ThemeMode get themeMode => _themeMode;
  UbaaAccent get accent => _accent;
  bool get adjustMidnightDeadline => _adjustMidnightDeadline;

  void attach(DevicePreferences store, {required bool startupResolved}) {
    _themeStore = store;
    if (!startupResolved) {
      unawaited(_restoreTheme());
      unawaited(_restoreAccent());
      unawaited(_restoreAdjustMidnightDeadline());
    } else {
      unawaited(_nativeTheme.apply(_themeMode.name));
    }
  }

  bool get _canWriteAccountMirror => _accounts?.ephemeral != true;

  /// 绑定或解绑当前登录账号的外观偏好（退出登录后 `accent`/`adjust_midnight_deadline` 回退默认）。
  void attachAccount(
    LocalAccountStore? accounts, {
    CloudSyncService? cloudSync,
  }) {
    _accounts = accounts;
    _cloudSync = cloudSync;
    _accentRevision++;
    _midnightRevision++;
    final prefs = accounts?.initialPrefs;
    final syncTheme = prefs?['sync_theme_mode'] == 'true';
    applySyncedPreferences({
      'accent': prefs?['accent'],
      'adjust_midnight_deadline': prefs?['adjust_midnight_deadline'],
      if (syncTheme && prefs!.containsKey('theme')) 'theme': prefs['theme'],
    }, forceSyncTheme: syncTheme);
    if (accounts == null) {
      unawaited(_themeStore.clearMirror().catchError((Object _) {}));
    }
  }

  /// 合入来自云端同步的外观偏好并回写冷启动投影。
  void applySyncedPreferences(
    Map<String, String?> applied, {
    bool forceSyncTheme = false,
  }) {
    if (_isDisposed()) return;
    var changed = false;
    if (applied.containsKey('accent')) {
      final raw = applied['accent'];
      final parsed = raw == null
          ? UbaaAccent.blue
          : UbaaAccent.parse(_decodeJsonString(raw));
      if (parsed != _accent) {
        _accentRevision++;
        _accent = parsed;
        changed = true;
      }
      if (_canWriteAccountMirror) {
        unawaited(
          _themeStore.writeAccent(parsed.name).catchError((Object _) {}),
        );
      }
    }
    if (applied.containsKey('adjust_midnight_deadline')) {
      final raw = applied['adjust_midnight_deadline'];
      final value = raw != null && _decodeJsonBool(raw) == true;
      if (value != _adjustMidnightDeadline) {
        _midnightRevision++;
        _adjustMidnightDeadline = value;
        changed = true;
      }
      if (_canWriteAccountMirror) {
        unawaited(
          _themeStore
              .writeAdjustMidnightDeadline(value)
              .catchError((Object _) {}),
        );
      }
    }
    if ((forceSyncTheme || _cloudSync?.value.syncThemeMode == true) &&
        applied.containsKey('theme')) {
      final raw = applied['theme'];
      final modeName = raw == null ? 'system' : _decodeJsonString(raw);
      final mode =
          ThemeMode.values.where((m) => m.name == modeName).firstOrNull ??
          ThemeMode.system;
      if (mode != _themeMode) {
        _themeRevision++;
        _themeMode = mode;
        changed = true;
      }
      if (_canWriteAccountMirror) {
        unawaited(_themeStore.write(mode.name).catchError((Object _) {}));
      }
      unawaited(_nativeTheme.apply(mode.name));
    }
    if (changed) _onChanged();
  }

  static String? _decodeJsonString(String raw) {
    try {
      final value = jsonDecode(raw);
      return value is String ? value : null;
    } on FormatException {
      return null;
    }
  }

  static bool? _decodeJsonBool(String raw) {
    try {
      final value = jsonDecode(raw);
      return value is bool ? value : null;
    } on FormatException {
      return null;
    }
  }

  void setThemeMode(ThemeMode value) {
    _themeRevision++;
    _themeMode = value;
    _onChanged();
    unawaited(_themeStore.write(value.name).catchError((Object _) {}));
    unawaited(_nativeTheme.apply(value.name));
    if (_cloudSync?.value.syncThemeMode == true) {
      unawaited(
        _cloudSync!
            .setPreference('theme', value.name)
            .catchError((Object _) {}),
      );
    }
  }

  void setAccent(UbaaAccent value) {
    if (value == _accent) return;
    _accentRevision++;
    _accent = value;
    _onChanged();
    if (_canWriteAccountMirror) {
      unawaited(_themeStore.writeAccent(value.name).catchError((Object _) {}));
    }
    unawaited(
      _accounts?.writeValue('accent', value.name).catchError((Object _) {}) ??
          Future<void>.value(),
    );
  }

  void setAdjustMidnightDeadline(bool value) {
    if (value == _adjustMidnightDeadline) return;
    _midnightRevision++;
    _adjustMidnightDeadline = value;
    _onChanged();
    if (_canWriteAccountMirror) {
      unawaited(
        _themeStore
            .writeAdjustMidnightDeadline(value)
            .catchError((Object _) {}),
      );
    }
    unawaited(
      _accounts
              ?.writeValue('adjust_midnight_deadline', value)
              .catchError((Object _) {}) ??
          Future<void>.value(),
    );
  }

  Future<void> _restoreAdjustMidnightDeadline() async {
    final revision = _midnightRevision;
    final value = await _themeStore.readAdjustMidnightDeadline();
    if (!_isDisposed() &&
        revision == _midnightRevision &&
        value != _adjustMidnightDeadline) {
      _adjustMidnightDeadline = value;
      _onChanged();
    }
  }

  Future<void> _restoreAccent() async {
    final revision = _accentRevision;
    final value = UbaaAccent.parse(await _themeStore.readAccent());
    // 本次打开后用户已选择的主题色优先于迟到的读取结果。
    if (!_isDisposed() && revision == _accentRevision && value != _accent) {
      _accent = value;
      _onChanged();
    }
  }

  Future<void> _restoreTheme() async {
    final revision = _themeRevision;
    final mode = await _themeStore.read();
    if (!_isDisposed() && revision == _themeRevision) {
      final value = ThemeMode.values.byName(mode);
      if (value != _themeMode) {
        _themeMode = value;
        _onChanged();
      }
      unawaited(_nativeTheme.apply(mode));
    }
  }
}

Future<(ThemeMode, UbaaAccent, bool, bool)> readStartupAppearance(
  PreferenceValues preferences,
  Future<ThemeMode> Function()? readThemeMode,
  Future<UbaaAccent> Function()? readAccent,
) async {
  final themeStore = DevicePreferences(values: preferences);
  final (theme, accent, midnight) = await (
    _readStartupPreference(
      readThemeMode ??
          () async => ThemeMode.values.byName(await themeStore.read()),
      ThemeMode.system,
    ),
    _readStartupPreference(
      readAccent ?? () async => UbaaAccent.parse(await themeStore.readAccent()),
      UbaaAccent.blue,
    ),
    _readStartupPreference(themeStore.readAdjustMidnightDeadline, false),
  ).wait;
  return (
    theme.value,
    accent.value,
    midnight.value,
    theme.resolved && accent.resolved && midnight.resolved,
  );
}

Future<({T value, bool resolved})> _readStartupPreference<T>(
  Future<T> Function() read,
  T fallback,
) async {
  try {
    var timedOut = false;
    final value = await Future<T>.sync(read).timeout(
      const Duration(milliseconds: 300),
      onTimeout: () {
        timedOut = true;
        return fallback;
      },
    );
    return (value: value, resolved: !timedOut);
  } on Object {
    return (value: fallback, resolved: false);
  }
}
