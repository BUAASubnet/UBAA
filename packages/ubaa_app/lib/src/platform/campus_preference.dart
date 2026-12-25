import 'package:ubaa_app/domain.dart';

import 'infrastructure/preferences.dart';

abstract interface class CampusPreferenceStore {
  Future<CampusPreference> read(String account);
  Future<void> write(String account, CampusPreference value);
  Future<void> clearAccount(String account);
}

final class PreferencesCampusPreferenceStore
    implements CampusPreferenceStore, AccountPreferenceMigration {
  PreferencesCampusPreferenceStore({
    required String scope,
    PreferenceValues? values,
  }) : _store = AccountPreferences(
         scope: scope,
         kind: 'campus_preference',
         values: values,
         decode: _decode,
         encode: (preference) => preference.wireName,
       );

  final AccountPreferences<CampusPreference> _store;

  static CampusPreference _decode(Object? value) {
    for (final preference in CampusPreference.values) {
      if (value == preference.wireName) return preference;
    }
    throw const FormatException();
  }

  Future<T> _safe<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on FormatException {
      throw const FormatException('校区偏好格式无效');
    }
  }

  @override
  Future<bool> migrateAccount(String previous, String current) =>
      _safe(() => _store.migrateAccount(previous, current));

  @override
  Future<CampusPreference> read(String account) async =>
      await _safe<CampusPreference?>(() => _store.read(account)) ??
      CampusPreference.auto;

  @override
  Future<void> write(String account, CampusPreference value) =>
      value == CampusPreference.auto
      ? clearAccount(account)
      : _safe(() => _store.write(account, value));

  @override
  Future<void> clearAccount(String account) => _store.clear(account);
}
