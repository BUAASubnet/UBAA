import 'dart:async';
import 'dart:convert';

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

  /// 收集现有本地偏好用于一次幂等迁入 `BridgeSyncStore`（键名严格对齐 `kv_sync.rs`）。
  Future<Map<String, String>> collectLegacyPreferencesForSync(
    String accountKey, {
    ThemePreferenceStore? themeStore,
  }) async {
    final entries = <String, String>{};
    if (accountKey.isEmpty) return entries;
    try {
      final campus = await campusPreferenceStore.read(accountKey);
      if (campus != CampusPreference.auto) {
        entries['campus_preference'] = jsonEncode(campus.wireName);
      }
    } on Object {}
    try {
      final places = await placeStore.read(accountKey);
      final shortcuts = places['home.shortcuts'];
      if (shortcuts != null && shortcuts.isNotEmpty) {
        entries['home_shortcuts'] = jsonEncode(shortcuts);
      }
      if (places['classroom'] case final v? when v.isNotEmpty) {
        entries['places.classroom'] = jsonEncode(v);
      }
      if (places['libbook'] case final v? when v.isNotEmpty) {
        entries['places.libbook'] = jsonEncode(v);
      }
    } on Object {}
    try {
      final filters = await bykcFilterStore.read(accountKey);
      if (filters != null && !filters.isDefault) {
        entries['bykc.statuses'] = jsonEncode([
          for (final s in BykcCourseStatus.values)
            if (filters.statuses.contains(s)) s.name,
        ]);
        entries['bykc.categories'] = jsonEncode(
          filters.categories.toList()..sort(),
        );
        entries['bykc.campuses'] = jsonEncode(
          filters.campuses.toList()..sort(),
        );
        entries['bykc.hide_agenda_conflicts'] = jsonEncode(
          filters.hideAgendaConflicts,
        );
      }
    } on Object {}
    try {
      final reminder = await reminderStore.read(accountKey);
      entries['reminders.enabled'] = jsonEncode(reminder.enabled);
      if (reminder.manualEnabled != null) {
        entries['reminders.manual_enabled'] = jsonEncode(
          reminder.manualEnabled,
        );
      }
      if (reminder.weekDoneKey != null) {
        entries['reminders.week_done_key'] = jsonEncode(reminder.weekDoneKey);
      }
      if (reminder.termDoneKey != null) {
        entries['reminders.term_done_key'] = jsonEncode(reminder.termDoneKey);
      }
    } on Object {}
    if (themeStore != null) {
      try {
        final accent = await themeStore.readAccent(accountId: accountKey);
        if (accent != null && accent.isNotEmpty) {
          entries['accent'] = jsonEncode(accent);
        }
        final midnight = await themeStore.readAdjustMidnightDeadline(
          accountId: accountKey,
        );
        entries['adjust_midnight_deadline'] = jsonEncode(midnight);
      } on Object {}
    }
    return entries;
  }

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
      final value = await _stores.campusPreferenceStore.read(owner.accountKey);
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
      if (revision == _campusPreferenceRevision && !_session.isDisposed) {
        await _session.setCampusPreference(value);
        unawaited(
          owner.cloudSync
                  ?.setPreference('campus_preference', value.wireName)
                  .catchError((Object _) {}) ??
              Future<void>.value(),
        );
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
      unawaited(
        owner.cloudSync
                ?.setPreference('bykc.statuses', null)
                .catchError((Object _) {}) ??
            Future<void>.value(),
      );
    } else {
      await owner.trackWrite(
        _stores.bykcFilterStore.write(owner.accountKey, value),
      );
      unawaited(
        owner.cloudSync
                ?.setPreference(
                  'bykc.hide_agenda_conflicts',
                  value.hideAgendaConflicts,
                )
                .catchError((Object _) {}) ??
            Future<void>.value(),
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
