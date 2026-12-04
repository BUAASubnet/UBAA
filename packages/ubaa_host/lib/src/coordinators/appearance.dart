import 'dart:async';

import 'package:flutter/material.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

final _resolvedStartupAppearances = Expando<Object>();

/// 记录诊断对象对应的启动外观已在首帧前解析完成。
void markStartupAppearanceResolved(Object diagnostics) {
  _resolvedStartupAppearances[diagnostics] = Object();
}

/// 诊断对象对应的启动外观是否已在首帧前解析完成。
bool isStartupAppearanceResolved(Object diagnostics) =>
    _resolvedStartupAppearances[diagnostics] != null;

/// 宿主主题模式与主题色状态及持久化协调器。
final class HostAppearance {
  HostAppearance({
    required ThemeMode initialThemeMode,
    required UbaaAccent initialAccent,
    required NativeThemeSync nativeTheme,
    required bool Function() isDisposed,
    required VoidCallback onChanged,
  }) : _themeMode = initialThemeMode,
       _accent = initialAccent,
       _nativeTheme = nativeTheme,
       _isDisposed = isDisposed,
       _onChanged = onChanged;

  final NativeThemeSync _nativeTheme;
  final bool Function() _isDisposed;
  final VoidCallback _onChanged;

  late ThemePreferenceStore _themeStore;
  int _themeRevision = 0;
  ThemeMode _themeMode;
  int _accentRevision = 0;
  UbaaAccent _accent;

  ThemeMode get themeMode => _themeMode;
  UbaaAccent get accent => _accent;

  void attach(ThemePreferenceStore store, {required bool startupResolved}) {
    _themeStore = store;
    if (!startupResolved) {
      unawaited(_restoreTheme());
      unawaited(_restoreAccent());
    } else {
      unawaited(_nativeTheme.apply(_themeMode.name));
    }
  }

  void setThemeMode(ThemeMode value) {
    _themeRevision++;
    _themeMode = value;
    _onChanged();
    unawaited(_themeStore.write(value.name).catchError((Object _) {}));
    unawaited(_nativeTheme.apply(value.name));
  }

  void setAccent(UbaaAccent value) {
    if (value == _accent) return;
    _accentRevision++;
    _accent = value;
    _onChanged();
    unawaited(_themeStore.writeAccent(value.name).catchError((Object _) {}));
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
