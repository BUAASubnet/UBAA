import 'dart:async';

import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';

class HostLocalDataStores {
  const HostLocalDataStores({
    required this.campusPreferenceStore,
    required this.placeStore,
    required this.recentFeatureStore,
    required this.bykcFilterStore,
    required this.reminderStore,
    this.systemCalendarStore,
    required this.cgyyDefaultsStore,
    this.gradeScoreStore,
    this.receipt,
    this.gateway,
    this.systemCalendarGateway,
    this.webView,
  });

  final CampusPreferenceStore campusPreferenceStore;
  final PlacePreferenceStore placeStore;
  final RecentFeatureStore recentFeatureStore;
  final BykcCourseFilterStore bykcFilterStore;
  final YgdkReminderStore reminderStore;
  final SystemCalendarSyncStore? systemCalendarStore;
  final CgyyReservationDefaultsStore cgyyDefaultsStore;
  final GradeScoreStore? gradeScoreStore;
  final AccountPreferences<String>? receipt;
  final ScheduleWidgetGateway? gateway;
  final SystemCalendarGateway? systemCalendarGateway;
  final PlatformWebViewCapability? webView;

  /// 所有按账号隔离的本机存储清单；清理与常规迁移共用同一声明源。
  List<AccountScopedStore> get _accountStores => [
    ?gradeScoreStore,
    reminderStore,
    ?systemCalendarStore,
    bykcFilterStore,
    cgyyDefaultsStore,
    recentFeatureStore,
    placeStore,
    campusPreferenceStore,
  ];

  /// 除 `placeStore`（迁移后需触发恢复）和 `campusPreferenceStore`（`auto` 时需清除别名）
  /// 外，所有参与常规迁移的账号级存储。
  Iterable<AccountPreferenceMigration> get _standardMigratableStores =>
      _accountStores
          .where(
            (store) =>
                !identical(store, placeStore) &&
                !identical(store, campusPreferenceStore),
          )
          .whereType<AccountPreferenceMigration>();

  Future<void> clearPlatformState() async {
    await Future.wait([
      if (gateway != null) gateway!.begin(null).then<void>((_) {}),
      if (systemCalendarGateway != null)
        SystemCalendarSyncEngine(
          systemCalendarGateway!,
        ).clearManagedCalendars(),
      if (webView != null) webView!.clearAllData(),
    ]);
  }

  Future<void> reconcilePreferences(LocalAccountStore? accounts) async {
    if (accounts is! AccountStateStore) return;
    final previous = await receipt?.read('current');
    if (previous == null) return;
    final state = await accounts.read();
    if (state == null || state.owner?.dataId == previous) return;
    await clearPlatformState();
    await _clearPreferences({previous});
  }

  Future<void> clearSwitchedAccount(LocalAccount account) async {
    try {
      await _clearPreferences({account.id, account.username});
    } finally {
      await clearPlatformState();
    }
  }

  Future<void> _clearPreferences(Set<String> identities) async {
    (Object, StackTrace)? failure;
    for (final identity in identities) {
      for (final store in _accountStores) {
        try {
          await store.clearAccount(identity);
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
    final receipt = this.receipt;
    if (receipt != null && identities.contains(await receipt.read('current'))) {
      await receipt.clear('current');
    }
  }
}

class HostLocalData {
  HostLocalData({
    required AppSession session,
    required HostLocalDataStores stores,
    required bool Function() isMounted,
    required Future<void> Function(AuthenticatedSession) restorePlaces,
    required VoidCallback preferencesChanged,
  }) : _session = session,
       _stores = stores,
       _isMounted = isMounted,
       _restorePlaces = restorePlaces,
       _preferencesChanged = preferencesChanged,
       owner = session.current {
    owner.finishPreferences = () => preferenceMigration;
    owner.clearPlatformState = stores.clearPlatformState;
    if (stores.receipt case final receipt?) {
      preferenceMigration = receipt.write('current', owner.accountKey);
    }
  }

  final AppSession _session;
  final AuthenticatedSession owner;
  final HostLocalDataStores _stores;
  final bool Function() _isMounted;
  final Future<void> Function(AuthenticatedSession) _restorePlaces;
  final VoidCallback _preferencesChanged;

  CampusPreference? _savedCampusChoice;
  int _campusPreferenceRevision = 0;
  bool _campusRestoreRequired = true;
  final _preferenceAliases = <String>{};
  Future<void> preferenceMigration = Future.value();

  void syncCampusPreference({required bool migrating}) {
    if (_campusRestoreRequired || (migrating && _savedCampusChoice == null)) {
      _campusRestoreRequired = false;
      unawaited(_restoreCampusPreference());
    }
  }

  Future<void> _restoreCampusPreference() async {
    final revision = _campusPreferenceRevision;
    try {
      await preferenceMigration;
      owner.checkCurrent();
      final accounts = owner.accounts;
      final snapshot = owner.sharedSnapshot;
      final desktop = accounts is DesktopAccountStore && snapshot != null;
      var value = desktop ? snapshot.state.campusPreference : null;
      if (value == null) {
        value = await _stores.campusPreferenceStore.read(owner.accountKey);
        owner.checkCurrent();
        if (desktop && revision == _campusPreferenceRevision) {
          value = await accounts.saveCampus(snapshot, value, migrate: true);
        }
      }
      owner.checkCurrent();
      if (revision == _campusPreferenceRevision && !_session.isDisposed) {
        await _session.setCampusPreference(value);
      }
    } on Object {
      // 偏好损坏或账号已离开时，继续使用当前校区状态。
    }
  }

  Future<void> campusPreferenceChanged(CampusPreference value) async {
    try {
      owner.checkCurrent();
      final revision = ++_campusPreferenceRevision;
      final write = preferenceMigration.then((_) async {
        owner.checkCurrent();
        if (revision != _campusPreferenceRevision) return;
        final accounts = owner.accounts;
        final snapshot = owner.sharedSnapshot;
        if (accounts is DesktopAccountStore && snapshot != null) {
          await accounts.saveCampus(snapshot, value);
        } else {
          await _stores.campusPreferenceStore.write(owner.accountKey, value);
        }
        owner.checkCurrent();
        _savedCampusChoice = value;
      });
      preferenceMigration = write.then<void>(
        (_) {},
        onError: (Object _, StackTrace _) {},
      );
      await write;
      owner.checkCurrent();
      if (revision == _campusPreferenceRevision && !_session.isDisposed) {
        await _session.setCampusPreference(value);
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

  bool migratePreferences(List<String> aliases) {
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
          for (final store in _stores._standardMigratableStores) {
            owner.checkCurrent();
            changed =
                await store.migrateAccount(alias, owner.accountKey) || changed;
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
          } else if (campusStore
              case final AccountPreferenceMigration migration) {
            await migration.migrateAccount(alias, owner.accountKey);
          }
        } on Object {
          retry = true;
        }
        if (retry && owner.isActive) {
          _preferenceAliases.remove(alias);
        }
      });
    }
    return enqueued;
  }

  Future<List<FeatureId>> readRecentFeatures() async {
    await preferenceMigration;
    owner.checkCurrent();
    final value = await _stores.recentFeatureStore.read(owner.accountKey);
    owner.checkCurrent();
    return value;
  }

  Future<void> saveRecentFeatures(List<FeatureId> value) async {
    await preferenceMigration;
    owner.checkCurrent();
    await owner.trackWrite(
      _stores.recentFeatureStore.write(owner.accountKey, value),
    );
    owner.checkCurrent();
  }

  Future<void> logoutLocalOwner() => _session.logoutOwner(owner);

  Future<BykcCourseFilters?> readBykcFilters() async {
    await preferenceMigration;
    owner.checkCurrent();
    final value = await _stores.bykcFilterStore.read(owner.accountKey);
    owner.checkCurrent();
    return value;
  }

  Future<void> saveBykcFilters(BykcCourseFilters value) async {
    await preferenceMigration;
    try {
      owner.checkCurrent();
    } on BackendException {
      throw UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
    }
    if (value.isDefault) {
      await _stores.bykcFilterStore.clearAccount(owner.accountKey);
    } else {
      await owner.trackWrite(
        _stores.bykcFilterStore.write(owner.accountKey, value),
      );
    }
    try {
      owner.checkCurrent();
    } on BackendException {
      throw UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
    }
  }

  Future<void> logoutAndClearLocalData() async {
    final identities = {
      if (owner.accountKey.isNotEmpty) owner.accountKey,
      ..._preferenceAliases,
    };
    try {
      await _session.logoutOwner(
        owner,
        clearAccount: true,
        clearPreferences: () => _stores._clearPreferences(identities),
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
