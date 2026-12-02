part of 'ubaa_app_host.dart';

extension _UbaaAppHostLocalData on _UbaaAppHostState {
  void _unbindCampusPreference() {
    if (_campusPreferenceOwner == null) return;
    _campusPreferenceOwner = null;
    _campusPreferenceChanged = null;
    _savedCampusChoice = null;
    _campusRestoreRequired = true;
    _campusPreferenceRevision++;
  }

  void _syncCampusPreference(
    LocalDataOwnerScope owner, {
    required bool migrating,
  }) {
    if (_campusPreferenceOwner?.accountKey != owner.accountKey) {
      _unbindCampusPreference();
    } else if (_campusPreferenceOwner case final previous?) {
      try {
        previous.checkCurrent();
      } on BackendException {
        _unbindCampusPreference();
      }
    }
    if (owner.accountKey.isEmpty) return;
    if (_campusPreferenceOwner == null) {
      _campusPreferenceOwner = owner;
      _campusPreferenceChanged = (value) => _setCampusPreference(owner, value);
    }
    if (_controller.isRebuildingBackend) {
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
      await _preferenceMigration;
      owner.checkCurrent();
      final value = await _campusPreferenceStore.read(owner.accountKey);
      owner.checkCurrent();
      if (revision == _campusPreferenceRevision &&
          !_controller.isRebuildingBackend) {
        await _controller.setCampusPreference(value);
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
      final write = _preferenceMigration.then((_) async {
        owner.checkCurrent();
        if (revision != _campusPreferenceRevision) return;
        await _campusPreferenceStore.write(owner.accountKey, value);
        owner.checkCurrent();
        _savedCampusChoice = value;
      });
      _preferenceMigration = write.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      await write;
      owner.checkCurrent();
      if (revision == _campusPreferenceRevision &&
          !_controller.isRebuildingBackend) {
        await _controller.setCampusPreference(value);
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

  void _migratePreferences(LocalDataOwnerScope owner) {
    if (_preferenceOwner != owner.accountKey) {
      _preferenceOwner = owner.accountKey;
      _preferenceAliases.clear();
    }
    for (final alias in owner.identities) {
      if (alias == owner.accountKey || !_preferenceAliases.add(alias)) continue;
      _preferenceMigration = _preferenceMigration.then((_) async {
        var retry = false;
        try {
          owner.checkCurrent();
          var changed = false;
          try {
            changed = await _placeStore.migrateAccount(alias, owner.accountKey);
          } finally {
            // 规范键的合并值可能已写入，即使旧键清理失败也要重读。
            owner.checkCurrent();
            if (mounted) await _restorePlaces(owner);
          }
          for (final store in <Object>[
            _recentFeatureStore,
            _bykcFilterStore,
            _reminderStore,
            _cgyyDefaultsStore,
          ]) {
            owner.checkCurrent();
            if (store is AccountPreferenceMigration) {
              changed =
                  await store.migrateAccount(alias, owner.accountKey) ||
                  changed;
            }
          }
          owner.checkCurrent();
          if (mounted && changed) _preferencesChanged();
        } on Object {
          retry = true;
        }
        try {
          owner.checkCurrent();
          final campusStore = _campusPreferenceStore;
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

  Future<List<FeatureId>> _readRecentFeatures(LocalDataOwnerScope owner) async {
    await _preferenceMigration;
    owner.checkCurrent();
    final value = await _recentFeatureStore.read(owner.accountKey);
    owner.checkCurrent();
    return value;
  }

  Future<void> _saveRecentFeatures(
    LocalDataOwnerScope owner,
    List<FeatureId> value,
  ) async {
    await _preferenceMigration;
    owner.checkCurrent();
    await _recentFeatureStore.write(owner.accountKey, value);
    owner.checkCurrent();
  }

  Future<void> _logoutLocalOwner(LocalDataOwnerScope owner) async {
    owner.checkCurrent();
    await Future.wait([_controller.logout(), _revokeScheduleWidgets()]);
  }

  Future<BykcCourseFilters?> _readBykcFilters(LocalDataOwnerScope owner) async {
    await _preferenceMigration;
    owner.checkCurrent();
    final value = await _bykcFilterStore.read(owner.accountKey);
    owner.checkCurrent();
    return value;
  }

  Future<void> _saveBykcFilters(
    LocalDataOwnerScope owner,
    BykcCourseFilters value,
  ) async {
    await _preferenceMigration;
    try {
      owner.checkCurrent();
    } on BackendException {
      throw UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
    }
    if (value.isDefault) {
      await _bykcFilterStore.clearAccount(owner.accountKey);
    } else {
      await _bykcFilterStore.write(owner.accountKey, value);
    }
    try {
      owner.checkCurrent();
    } on BackendException {
      throw UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
    }
  }

  Future<void> _logoutAndClearLocalData(LocalDataOwnerScope owner) async {
    owner.checkCurrent();
    await Future.wait([
      _clearAccountLocalData(owner),
      _revokeScheduleWidgets(),
    ]);
  }

  Future<void> _clearAccountLocalData(LocalDataOwnerScope owner) async {
    owner.checkCurrent();
    try {
      await _controller.logout(
        clearSavedCredential: true,
        clearLocalData: () async {
          (Object, StackTrace)? failure;
          for (final identity in owner.identities) {
            for (final clear in [
              _gradeScoreStore.clearAccount,
              _reminderStore.clear,
              _bykcFilterStore.clearAccount,
              _cgyyDefaultsStore.clearAccount,
              _recentFeatureStore.clearAccount,
              _placeStore.clearAccount,
              _campusPreferenceStore.clearAccount,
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
