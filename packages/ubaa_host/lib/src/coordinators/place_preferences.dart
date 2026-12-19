import 'dart:async';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

/// 宿主按账号隔离的最近地点偏好读写与恢复协调器。
final class HostPlacePreferences {
  HostPlacePreferences({
    required PlacePreferenceStore Function() store,
    required Future<void> Function() migration,
    required bool Function() isDisposed,
    required VoidCallback onChanged,
  }) : _store = store,
       _migration = migration,
       _isDisposed = isDisposed,
       _onChanged = onChanged;

  final PlacePreferenceStore Function() _store;
  final Future<void> Function() _migration;
  final bool Function() _isDisposed;
  final VoidCallback _onChanged;

  Map<String, String> _values = {};
  final _pendingEdits = <String, ({String value, int revision})>{};
  int _editRevision = 0;

  Map<String, String> get values => _values;

  Future<void> restore(AuthenticatedSession owner) async {
    final value = await _store().read(owner.accountKey);
    if (!_isDisposed() && owner.isActive) {
      _values = {...value, ..._values};
      _onChanged();
    }
  }

  Future<void> save(
    AuthenticatedSession owner,
    String key,
    String value,
  ) async {
    try {
      owner.checkCurrent();
      if (!UiPlaceKeys.all.contains(key)) return;
      _values = {..._values, key: value};
      _pendingEdits[key] = (value: value, revision: ++_editRevision);
      if (!_isDisposed()) _onChanged();
      // 迁移和保存共用存储队列，保存只提交显式选择。
      await _migration();
      owner.checkCurrent();
      final edits = Map.of(_pendingEdits);
      if (edits.isEmpty) return;
      await owner.trackWrite(
        _store().mergePlaces(
          owner.accountKey,
          edits.map((key, edit) => MapEntry(key, edit.value)),
        ),
      );
      owner.checkCurrent();
      // 保存进行期间，用户可能又修改了同一地点。
      _pendingEdits.removeWhere((key, edit) => edits[key] == edit);
    } on Object {
      /* 普通偏好写失败不打断操作。 */
    }
  }
}
