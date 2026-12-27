import 'package:ubaa_app/domain.dart';

import 'infrastructure/preferences.dart';

abstract interface class SystemCalendarSyncStore {
  Future<SystemCalendarSyncSettings> read(String accountKey);
  Future<void> write(String accountKey, SystemCalendarSyncSettings settings);
  Future<void> clear(String accountKey);
}

/// 按账号持久化移动端系统日历单向同步设置与专属日历标识。
final class PreferencesSystemCalendarSyncStore
    implements SystemCalendarSyncStore, AccountPreferenceMigration {
  PreferencesSystemCalendarSyncStore({
    required String scope,
    PreferenceValues? values,
  }) : _store = AccountPreferences(
         scope: scope,
         kind: 'system-calendar-sync',
         values: values,
         decode: _decode,
         encode: (value) => {
           'enabled': value.enabled,
           'sources': value.sources.map((s) => s.name).toList()..sort(),
           'includeCompleted': value.includeCompleted,
           'calendarId': value.calendarId,
         },
       );

  final AccountPreferences<SystemCalendarSyncSettings> _store;

  static SystemCalendarSyncSettings _decode(Object? value) {
    if (value is! Map<String, dynamic> ||
        value['enabled'] is! bool ||
        value['includeCompleted'] is! bool ||
        value['sources'] is! List ||
        (value['calendarId'] != null && value['calendarId'] is! String)) {
      throw const FormatException('系统日历同步设置无效');
    }
    final sources = <SystemCalendarSource>{};
    for (final raw in value['sources'] as List) {
      if (raw is! String) throw const FormatException('系统日历来源无效');
      for (final candidate in SystemCalendarSource.values) {
        if (candidate.name == raw) {
          sources.add(candidate);
          break;
        }
      }
    }
    return SystemCalendarSyncSettings(
      enabled: value['enabled'] as bool,
      sources: sources,
      includeCompleted: value['includeCompleted'] as bool,
      calendarId: value['calendarId'] as String?,
    );
  }

  @override
  Future<bool> migrateAccount(String previous, String current) =>
      _store.migrateAccount(previous, current);

  @override
  Future<SystemCalendarSyncSettings> read(String accountKey) async =>
      await _store.read(accountKey) ?? const SystemCalendarSyncSettings();

  @override
  Future<void> write(String accountKey, SystemCalendarSyncSettings value) =>
      _store.write(accountKey, value);

  @override
  Future<void> clear(String accountKey) => _store.clear(accountKey);
}
