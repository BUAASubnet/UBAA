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
    required this.cgyyDefaultsStore,
    required this.gradeScoreStore,
  });

  final CampusPreferenceStore campusPreferenceStore;
  final PlacePreferenceStore placeStore;
  final RecentFeatureStore recentFeatureStore;
  final BykcCourseFilterStore bykcFilterStore;
  final YgdkReminderStore reminderStore;
  final CgyyReservationDefaultsStore cgyyDefaultsStore;
  final GradeScoreStore gradeScoreStore;
}

class HostLocalData {
  HostLocalData({
    required AppController Function() controller,
    required HostLocalDataStores stores,
    required bool Function() isMounted,
    required Future<void> Function(LocalDataOwnerScope) restorePlaces,
    required VoidCallback preferencesChanged,
    required Future<void> Function() revokeScheduleWidgets,
  }) : _controller = controller,
       _stores = stores,
       _isMounted = isMounted,
       _restorePlaces = restorePlaces,
       _preferencesChanged = preferencesChanged,
       _revokeScheduleWidgets = revokeScheduleWidgets;

  final AppController Function() _controller;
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
    if (_controller().isRebuildingBackend) {
      _campusRestoreRequired = true;
      return;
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
      final controller = _controller();
      if (revision == _campusPreferenceRevision &&
          !controller.isRebuildingBackend) {
        await controller.setCampusPreference(value);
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
      // 保存与别名迁移按调用顺序执行，自动识别也可以覆盖旧别名。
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
      final controller = _controller();
      if (revision == _campusPreferenceRevision &&
          !controller.isRebuildingBackend) {
        await controller.setCampusPreference(value);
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

  void migratePreferences(LocalDataOwnerScope owner) {
    if (_preferenceOwner != owner.accountKey) {
      _preferenceOwner = owner.accountKey;
      _preferenceAliases.clear();
    }
    for (final alias in owner.identities) {
      if (alias == owner.accountKey || !_preferenceAliases.add(alias)) continue;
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
            // 规范键的合并值可能已写入，即使旧键清理失败也要重读。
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
    await Future.wait([_controller().logout(), _revokeScheduleWidgets()]);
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

  Future<void> logoutAndClearLocalData(LocalDataOwnerScope owner) async {
    owner.checkCurrent();
    await Future.wait([
      _clearAccountLocalData(owner),
      _revokeScheduleWidgets(),
    ]);
  }

  Future<void> _clearAccountLocalData(LocalDataOwnerScope owner) async {
    owner.checkCurrent();
    try {
      await _controller().logout(
        clearSavedCredential: true,
        clearLocalData: () async {
          (Object, StackTrace)? failure;
          for (final identity in owner.identities) {
            for (final clear in [
              _stores.gradeScoreStore.clearAccount,
              _stores.reminderStore.clear,
              _stores.bykcFilterStore.clearAccount,
              _stores.cgyyDefaultsStore.clearAccount,
              _stores.recentFeatureStore.clearAccount,
              _stores.placeStore.clearAccount,
              _stores.campusPreferenceStore.clearAccount,
            ]) {
              try {
                await clear(identity);
              } on Object catch (error, stack) {
                failure ??= (error, stack);
              }
            }
          }
          if (failure != null) {
            Error.throwWithStackTrace(failure.$1, failure.$2);
          }
        },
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
