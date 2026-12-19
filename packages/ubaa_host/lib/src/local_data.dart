import 'dart:async';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

class HostLocalDataStores {
  const HostLocalDataStores({
    required this.campusPreferenceStore,
    required this.placeStore,
    required this.recentFeatureStore,
    required this.bykcFilterStore,
    required this.reminderStore,
    this.study,
    required this.cgyyDefaultsStore,
    required this.gradeScoreStore,
  });

  final CampusPreferenceStore campusPreferenceStore;
  final PlacePreferenceStore placeStore;
  final RecentFeatureStore recentFeatureStore;
  final BykcCourseFilterStore bykcFilterStore;
  final YgdkReminderStore reminderStore;
  final StudyReminderStore? study;
  final CgyyReservationDefaultsStore cgyyDefaultsStore;
  final GradeScoreStore gradeScoreStore;
}

class HostLocalData {
  HostLocalData({
    required AppSession Function() session,
    required HostLocalDataStores stores,
    required bool Function() isMounted,
    required Future<void> Function(LocalDataOwnerScope) restorePlaces,
    required VoidCallback preferencesChanged,
    required Future<void> Function() revokeScheduleWidgets,
  }) : _session = session,
       _stores = stores,
       _isMounted = isMounted,
       _restorePlaces = restorePlaces,
       _preferencesChanged = preferencesChanged,
       _revokeScheduleWidgets = revokeScheduleWidgets;

  final AppSession Function() _session;
  final HostLocalDataStores _stores;
  final bool Function() _isMounted;
  final Future<void> Function(LocalDataOwnerScope) _restorePlaces;
  final VoidCallback _preferencesChanged;
  final Future<void> Function() _revokeScheduleWidgets;

  LocalDataOwnerScope? _campusPreferenceOwner;
  Future<void> Function(CampusPreference)? campusPreferenceChanged;
  CampusPreference? _savedCampusChoice;
  int _campusPreferenceRevision = 0;
  bool _campusRestoreRequired = true;
  String? _preferenceOwner;
  final _preferenceAliases = <String>{};
  Future<void> preferenceMigration = Future.value();

  void unbindCampusPreference() {
    if (_campusPreferenceOwner == null) return;
    _campusPreferenceOwner = null;
    campusPreferenceChanged = null;
    _savedCampusChoice = null;
    _campusRestoreRequired = true;
    _campusPreferenceRevision++;
  }

  void syncCampusPreference(
    LocalDataOwnerScope owner, {
    required bool migrating,
  }) {
    if (_campusPreferenceOwner?.accountKey != owner.accountKey) {
      unbindCampusPreference();
    } else if (_campusPreferenceOwner case final previous?) {
      try {
        previous.checkCurrent();
      } on BackendException {
        unbindCampusPreference();
      }
    }
    if (owner.accountKey.isEmpty) return;
    if (_campusPreferenceOwner == null) {
      _campusPreferenceOwner = owner;
      campusPreferenceChanged = (value) => _setCampusPreference(owner, value);
    }
    if (_campusRestoreRequired || (migrating && _savedCampusChoice == null)) {
      _campusRestoreRequired = false;
      unawaited(_restoreCampusPreference(owner));
    }
  }

  Future<void> _restoreCampusPreference(LocalDataOwnerScope owner) async {
    final revision = _campusPreferenceRevision;
    try {
      await preferenceMigration;
      owner.checkCurrent();
      final value = await _stores.campusPreferenceStore.read(owner.accountKey);
      owner.checkCurrent();
      if (revision == _campusPreferenceRevision && !_session().isDisposed) {
        await _session().setCampusPreference(value);
      }
    } on Object {
      // 偏好损坏或账号已离开时，继续使用当前校区状态。
    }
  }

  Future<void> _setCampusPreference(
    LocalDataOwnerScope owner,
    CampusPreference value,
  ) async {
    try {
      owner.checkCurrent();
      final revision = ++_campusPreferenceRevision;
      final write = preferenceMigration.then((_) async {
        owner.checkCurrent();
        if (revision != _campusPreferenceRevision) return;
        await _stores.campusPreferenceStore.write(owner.accountKey, value);
        owner.checkCurrent();
        _savedCampusChoice = value;
      });
      preferenceMigration = write.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      await write;
      owner.checkCurrent();
      if (revision == _campusPreferenceRevision && !_session().isDisposed) {
        await _session().setCampusPreference(value);
      }
    } on BackendException catch (error) {
      throw UbaaErrorMapper.fromException(error);
    } on Object {
      throw const UiError(
        code: UbaaErrorCode.internalError,
        title: '校区设置未完成',
        message: '请重试校区设置',
      );
    }
  }

  AccountPreferences<String>? _receipt;

  Future<void> reconcilePreferences(
    LocalAccountStore? accounts,
    AccountPreferences<String> receipt,
  ) async {
    if (accounts is! AccountStateStore) return;
    _receipt = receipt;
    final previous = await receipt.read('current');
    if (previous == null) return;
    final state = await accounts.read();
    if (state == null || state.owner?.dataId == previous) return;
    await _revokeScheduleWidgets();
    await _clearPreferences({previous});
  }

  bool migratePreferences(
    LocalDataOwnerScope owner, {
    List<String> aliases = const [],
  }) {
    if (_preferenceOwner != owner.accountKey) {
      _preferenceOwner = owner.accountKey;
      _preferenceAliases.clear();
      if (_receipt case final receipt?) {
        preferenceMigration = preferenceMigration.then((_) async {
          if (_preferenceOwner == owner.accountKey) {
            await receipt.write('current', owner.accountKey);
          }
        });
      }
    }
    var enqueued = false;
    for (final alias in aliases) {
      if (alias == owner.accountKey || !_preferenceAliases.add(alias)) continue;
      enqueued = true;
      preferenceMigration = preferenceMigration.then((_) async {
        var retry = false;
        try {
          owner.checkCurrent();
          var changed = false;
          try {
            changed = await _stores.placeStore.migrateAccount(
              alias,
              owner.accountKey,
            );
          } finally {
            owner.checkCurrent();
            if (_isMounted()) await _restorePlaces(owner);
          }
          for (final store in <Object>[
            _stores.recentFeatureStore,
            _stores.bykcFilterStore,
            _stores.reminderStore,
            _stores.cgyyDefaultsStore,
          ]) {
            owner.checkCurrent();
            if (store is AccountPreferenceMigration) {
              changed =
                  await store.migrateAccount(alias, owner.accountKey) ||
                  changed;
            }
          }
          owner.checkCurrent();
          if (_isMounted() && changed) _preferencesChanged();
        } on Object {
          retry = true;
        }
        try {
          owner.checkCurrent();
          final campusStore = _stores.campusPreferenceStore;
          if (_savedCampusChoice == CampusPreference.auto) {
            await campusStore.clearAccount(alias);
          } else if (campusStore is AccountPreferenceMigration) {
            await (campusStore as AccountPreferenceMigration).migrateAccount(
              alias,
              owner.accountKey,
            );
          }
        } on Object {
          retry = true;
        }
        if (retry && _preferenceOwner == owner.accountKey) {
          _preferenceAliases.remove(alias);
        }
      });
    }
    return enqueued;
  }

  Future<List<FeatureId>> readRecentFeatures(LocalDataOwnerScope owner) async {
    await preferenceMigration;
    owner.checkCurrent();
    final value = await _stores.recentFeatureStore.read(owner.accountKey);
    owner.checkCurrent();
    return value;
  }

  Future<void> saveRecentFeatures(
    LocalDataOwnerScope owner,
    List<FeatureId> value,
  ) async {
    await preferenceMigration;
    owner.checkCurrent();
    await _stores.recentFeatureStore.write(owner.accountKey, value);
    owner.checkCurrent();
  }

  Future<void> logoutLocalOwner(LocalDataOwnerScope owner) async {
    owner.checkCurrent();
    await _session().logout();
    await _revokeScheduleWidgets();
  }

  Future<BykcCourseFilters?> readBykcFilters(LocalDataOwnerScope owner) async {
    await preferenceMigration;
    owner.checkCurrent();
    final value = await _stores.bykcFilterStore.read(owner.accountKey);
    owner.checkCurrent();
    return value;
  }

  Future<void> saveBykcFilters(
    LocalDataOwnerScope owner,
    BykcCourseFilters value,
  ) async {
    await preferenceMigration;
    try {
      owner.checkCurrent();
    } on BackendException {
      throw UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
    }
    if (value.isDefault) {
      await _stores.bykcFilterStore.clearAccount(owner.accountKey);
    } else {
      await _stores.bykcFilterStore.write(owner.accountKey, value);
    }
    try {
      owner.checkCurrent();
    } on BackendException {
      throw UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
    }
  }

  Future<void> logoutAndClearLocalData(
    LocalDataOwnerScope owner, {
    List<String> aliases = const [],
  }) async {
    owner.checkCurrent();
    try {
      await _clearAccountLocalData(owner, aliases: aliases);
    } finally {
      await _revokeScheduleWidgets();
    }
  }

  Future<void> clearSwitchedAccount(LocalAccount owner) async {
    await preferenceMigration;
    try {
      final previous = _preferenceOwner;
      await _clearPreferences({
        owner.id,
        owner.username,
        if (previous != null &&
            (previous == owner.id ||
                previous == owner.username ||
                _preferenceAliases.contains(owner.username))) ...[
          previous,
          ..._preferenceAliases,
        ],
      });
    } finally {
      await _revokeScheduleWidgets();
    }
  }

  Future<void> _clearPreferences(Set<String> identities) async {
    (Object, StackTrace)? failure;
    for (final identity in identities) {
      for (final clear in [
        _stores.gradeScoreStore.clearAccount,
        _stores.reminderStore.clear,
        ?_stores.study?.clear,
        _stores.bykcFilterStore.clearAccount,
        _stores.cgyyDefaultsStore.clearAccount,
        _stores.recentFeatureStore.clearAccount,
        _stores.placeStore.clearAccount,
        _stores.campusPreferenceStore.clearAccount,
      ]) {
        try {
          await clear(identity);
        } on LocalAccountConflict {
          rethrow;
        } on Object catch (error, stack) {
          failure ??= (error, stack);
        }
      }
    }
    if (failure != null) {
      Error.throwWithStackTrace(failure.$1, failure.$2);
    }
    final receipt = _receipt;
    if (receipt != null && identities.contains(await receipt.read('current'))) {
      await receipt.clear('current');
      _preferenceOwner = null;
    }
  }

  Future<void> _clearAccountLocalData(
    LocalDataOwnerScope owner, {
    List<String> aliases = const [],
  }) async {
    owner.checkCurrent();
    final identities = {
      if (owner.accountKey.isNotEmpty) owner.accountKey,
      ...aliases,
    };
    try {
      await _session().logout(
        clearAccount: true,
        clearPreferences: () => _clearPreferences(identities),
      );
    } on LocalAccountConflict {
      throw const UiError(
        code: UbaaErrorCode.operationConflict,
        title: '本机数据清除未完成',
        message: '登录状态已变化或无法确认，本机数据清除未完成。请重新核实账号后再清除。',
      );
    } on Object {
      throw const UiError(
        code: UbaaErrorCode.internalError,
        kind: UbaaErrorKind.internal,
        title: '本机数据清除未完成',
        message: '部分本机数据未清除，请重试',
      );
    }
  }
}
