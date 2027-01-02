import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart'
    show Listenable, ValueListenable, ValueNotifier;
import 'package:ubaa_app/ubaa_app.dart';

/// 移动端系统日历单向同步协调器：负责权限、设置、防抖自动同步与清理。
final class SystemCalendarSyncCoordinator {
  SystemCalendarSyncCoordinator({
    required AppSession session,
    required SystemCalendarGateway? gateway,
    required ValueListenable<AgendaLiveState> agendaLiveState,
    required ValueListenable<({String? owner, YgdkReminderSettings settings})>
    reminder,
    ValueListenable<SystemCalendarReminderPolicy>? reminderPolicy,
    DevicePreferences? preferences,
    required bool Function() isDisposed,
    Duration debounce = const Duration(seconds: 2),
  }) : _session = session,
       _auth = session.current,
       _gateway = gateway,
       _agendaLiveState = agendaLiveState,
       _reminder = reminder,
       _reminderPolicy = reminderPolicy,
       _preferences = preferences,
       _isDisposed = isDisposed,
       _debounce = debounce,
       _sources = Listenable.merge([
         agendaLiveState,
         reminder,
         ?reminderPolicy,
         session.accountScope,
         session.store.scheduleTerms,
         session.store.scheduleWeeks,
         session.store.scheduleWeek,
         session.store.importedSchedule,
         session.store.homeTodos,
         session.store.ygdk,
       ]) {
    if (_gateway != null) {
      _sources.addListener(_onDataChanged);
      unawaited(_initialize());
    }
  }

  final AppSession _session;
  final AuthenticatedSession _auth;
  final SystemCalendarGateway? _gateway;
  final ValueListenable<AgendaLiveState> _agendaLiveState;
  final ValueListenable<({String? owner, YgdkReminderSettings settings})>
  _reminder;
  final ValueListenable<SystemCalendarReminderPolicy>? _reminderPolicy;
  final DevicePreferences? _preferences;
  final bool Function() _isDisposed;
  final Duration _debounce;
  final Listenable _sources;

  final ValueNotifier<SystemCalendarSyncState> _state = ValueNotifier(
    const SystemCalendarSyncState(),
  );

  Timer? _debounceTimer;
  bool _initialized = false;
  bool _syncing = false;
  bool _pendingSync = false;
  bool _disposed = false;
  int _generation = 0;

  bool get _active => !_disposed && !_isDisposed() && _auth.isActive;

  ValueListenable<SystemCalendarSyncState> get stateListenable => _state;

  SystemCalendarSyncAccess? get access => _gateway == null
      ? null
      : SystemCalendarSyncAccess(
          state: _state,
          setEnabled: setEnabled,
          updateSources: updateSources,
          setIncludeCompleted: setIncludeCompleted,
          syncNow: syncNow,
          openAppSettings: openAppSettings,
        );

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    if (_gateway != null) {
      _sources.removeListener(_onDataChanged);
    }
    _state.dispose();
  }

  Future<void> _initialize() async {
    final gateway = _gateway;
    if (gateway == null || !_active) return;
    final token = _generation;
    SystemCalendarSyncSettings settings;
    try {
      settings = await _auth.accounts.readCalendar();
    } on Object {
      settings = const SystemCalendarSyncSettings();
    }
    if (!_active || token != _generation) return;

    SystemCalendarPermissionStatus permission;
    try {
      permission = await gateway.permissionStatus();
    } on Object {
      permission = SystemCalendarPermissionStatus.notDetermined;
    }
    if (!_active || token != _generation) return;

    _initialized = true;
    _state.value = _state.value.copyWith(
      settings: settings,
      permission: permission,
      phase:
          settings.enabled &&
              permission != SystemCalendarPermissionStatus.granted
          ? SystemCalendarSyncPhase.permissionDenied
          : SystemCalendarSyncPhase.idle,
      clearError: true,
    );

    if (settings.enabled &&
        permission == SystemCalendarPermissionStatus.granted) {
      _scheduleAutoSync();
    }
  }

  void _onDataChanged() {
    if (!_active || !_initialized || !_state.value.settings.enabled) return;
    _scheduleAutoSync();
  }

  void _scheduleAutoSync() {
    if (!_active) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounce, () {
      _debounceTimer = null;
      if (_active && _state.value.settings.enabled) {
        unawaited(_runSync(interactive: false));
      }
    });
  }

  Future<void> setEnabled(bool enabled) async {
    final gateway = _gateway;
    if (gateway == null || !_active) return;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    final token = ++_generation;

    if (!enabled) {
      final previous = _state.value.settings;
      final next = previous.copyWith(enabled: false, clearCalendarId: true);
      await _persistSettings(next);
      if (!_active || token != _generation) return;
      _state.value = _state.value.copyWith(
        settings: next,
        phase: SystemCalendarSyncPhase.idle,
        syncedCount: 0,
        skippedCount: 0,
        clearLastSyncedAt: true,
        clearError: true,
      );
      try {
        final owner = await _preferences?.readCalendarOwnerAccountId();
        if (owner == null || owner == _auth.account.id) {
          await SystemCalendarSyncEngine(
            gateway,
            preferences: _preferences,
          ).clearManagedCalendars(preferredId: previous.calendarId);
        }
      } on Object catch (error, stack) {
        if (_active) {
          _auth.diagnostics.capture(
            DiagnosticOperation.agenda,
            error,
            stack,
            background: true,
          );
        }
      }
      return;
    }

    final granted = await _ensurePermission(interactive: true, token: token);
    if (!_active || token != _generation) return;
    if (!granted) return;

    final next = _state.value.settings.copyWith(enabled: true);
    await _persistSettings(next);
    if (!_active || token != _generation) return;
    _state.value = _state.value.copyWith(
      settings: next,
      permission: SystemCalendarPermissionStatus.granted,
      clearError: true,
    );
    await _runSync(interactive: true);
  }

  Future<void> updateSources(Set<SystemCalendarSource> sources) async {
    if (_gateway == null || !_active) return;
    final next = _state.value.settings.copyWith(
      sources: Set<SystemCalendarSource>.unmodifiable(sources),
    );
    await _persistSettings(next);
    if (!_active) return;
    _state.value = _state.value.copyWith(settings: next, clearError: true);
    if (next.enabled) {
      await _runSync(interactive: false);
    }
  }

  Future<void> setIncludeCompleted(bool includeCompleted) async {
    if (_gateway == null || !_active) return;
    final next = _state.value.settings.copyWith(
      includeCompleted: includeCompleted,
    );
    await _persistSettings(next);
    if (!_active) return;
    _state.value = _state.value.copyWith(settings: next, clearError: true);
    if (next.enabled) {
      await _runSync(interactive: false);
    }
  }

  Future<void> syncNow() async {
    if (_gateway == null || !_active) return;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    final token = ++_generation;
    final granted = await _ensurePermission(interactive: true, token: token);
    if (!_active || token != _generation || !granted) return;
    await _runSync(interactive: true);
  }

  Future<void> openAppSettings() async {
    final gateway = _gateway;
    if (gateway == null || !_active) return;
    await gateway.openAppSettings();
  }

  /// 应用从系统设置切回前台时刷新日历权限状态。
  Future<void> onAppResumed() async {
    final gateway = _gateway;
    if (gateway == null || !_active || !_initialized) return;
    final token = _generation;
    SystemCalendarPermissionStatus permission;
    try {
      permission = await gateway.permissionStatus();
    } on Object {
      return;
    }
    if (!_active || token != _generation) return;
    final current = _state.value;
    if (current.permission == permission) return;
    _state.value = current.copyWith(
      permission: permission,
      phase:
          permission == SystemCalendarPermissionStatus.granted &&
              current.phase == SystemCalendarSyncPhase.permissionDenied
          ? SystemCalendarSyncPhase.idle
          : current.phase,
      clearError: permission == SystemCalendarPermissionStatus.granted,
    );
    if (permission == SystemCalendarPermissionStatus.granted &&
        current.settings.enabled) {
      _scheduleAutoSync();
    }
  }

  Future<bool> _ensurePermission({
    required bool interactive,
    required int token,
  }) async {
    final gateway = _gateway!;
    SystemCalendarPermissionStatus status;
    try {
      status = await gateway.permissionStatus();
      if (status != SystemCalendarPermissionStatus.granted && interactive) {
        status = await gateway.requestPermission();
      }
    } on Object {
      status = SystemCalendarPermissionStatus.denied;
    }
    if (!_active || token != _generation) return false;
    if (status == SystemCalendarPermissionStatus.granted) {
      _state.value = _state.value.copyWith(permission: status);
      return true;
    }
    _state.value = _state.value.copyWith(
      permission: status,
      phase: SystemCalendarSyncPhase.permissionDenied,
      errorMessage: status == SystemCalendarPermissionStatus.restricted
          ? '系统限制了日历访问权限'
          : '未获得系统日历完整访问权限，请在系统设置中开启',
    );
    return false;
  }

  Future<void> _persistSettings(SystemCalendarSyncSettings settings) async {
    if (_auth.accountKey.isEmpty) return;
    try {
      await _auth.accounts.writeCalendar(settings);
    } on Object catch (error, stack) {
      if (_active) {
        _auth.diagnostics.capture(
          DiagnosticOperation.agenda,
          error,
          stack,
          background: true,
        );
      }
    }
  }

  Future<void> _runSync({required bool interactive}) async {
    final gateway = _gateway;
    if (gateway == null || !_active) return;
    if (_syncing) {
      _pendingSync = true;
      return;
    }
    final live = _agendaLiveState.value;
    final service = live.service;
    if (service == null || service.accountId == null) return;

    _syncing = true;
    final token = _generation;
    _state.value = _state.value.copyWith(
      phase: SystemCalendarSyncPhase.syncing,
      clearError: true,
    );

    try {
      final permission = await gateway.permissionStatus();
      if (!_active || token != _generation) return;
      if (permission != SystemCalendarPermissionStatus.granted) {
        _state.value = _state.value.copyWith(
          permission: permission,
          phase: SystemCalendarSyncPhase.permissionDenied,
          errorMessage: '未获得系统日历完整访问权限，请在系统设置中开启',
        );
        return;
      }

      final now = clock.now();
      final window = systemCalendarSyncWindow(now);
      final reminder = _reminder.value.owner == _auth.account.id
          ? _reminder.value.settings
          : const YgdkReminderSettings(enabled: false);
      final progress = _auth.store.ygdk.value.data?.data.summary;
      final weeks = _auth.store.scheduleWeeks.value.data?.data ?? const [];
      final week = homeWeekOn(weeks, agendaDay(campusDate(now)));
      final ygdkEnabled =
          reminder.enabled &&
          featureAudience(FeatureId.ygdk).matches(_session.accountScope.value);
      final route =
          _auth.store.scheduleTerms.value.data?.resolvedRoute ??
          ConnectionMode.direct;
      final query = AgendaQuery(
        route: route,
        term: live.term,
        from: agendaDate(window.from),
        to: agendaDate(window.to),
        now: agendaTime(now),
        includeHidden: false,
        ygdkEnabled: ygdkEnabled,
        ygdkWeekDone:
            (progress?.weekCount ?? 0) >= 4 ||
            (week != null &&
                reminder.weekDoneKey == '${week.term}:${week.serialNumber}'),
        ygdkTermDone:
            (progress?.observedTermCount ?? 0) >= 16 ||
            (live.term.isNotEmpty && reminder.termDoneKey == live.term),
      );
      final data = await service.query(query);
      if (!_active || token != _generation) return;

      final settings = _state.value.settings;
      final syncWatch = Stopwatch()..start();
      final SystemCalendarSyncReport report;
      try {
        report =
            await SystemCalendarSyncEngine(
              gateway,
              preferences: _preferences,
            ).sync(
              data: data,
              settings: settings,
              windowStart: window.from,
              windowEnd: window.to,
              isCurrent: () => _active && token == _generation,
              accountId: _auth.account.id,
              reminderPolicy:
                  _reminderPolicy?.value ?? SystemCalendarReminderPolicy.none,
            );
      } on Object catch (error, stack) {
        if (_active && token == _generation) {
          _auth.store.telemetry?.write(
            'agenda',
            elapsed: syncWatch.elapsed,
            error: UbaaErrorMapper.fromObject(error),
            cause: error,
            stack: stack,
          );
        }
        rethrow;
      }
      if (!_active || token != _generation) return;
      if (report.createdCount > 0 ||
          report.updatedCount > 0 ||
          report.deletedCount > 0) {
        _auth.store.telemetry?.write('agenda', elapsed: syncWatch.elapsed);
      }

      var updatedSettings = settings;
      if (settings.calendarId != report.calendarId) {
        updatedSettings = settings.copyWith(calendarId: report.calendarId);
        await _persistSettings(updatedSettings);
        if (!_active || token != _generation) return;
      }

      _state.value = _state.value.copyWith(
        settings: updatedSettings,
        permission: SystemCalendarPermissionStatus.granted,
        phase: SystemCalendarSyncPhase.synced,
        lastSyncedAt: now,
        syncedCount: report.syncedCount,
        skippedCount: report.skippedCount,
        clearError: true,
      );
    } on Object catch (error, stack) {
      if (_active && token == _generation) {
        _auth.diagnostics.capture(
          DiagnosticOperation.agenda,
          error,
          stack,
          background: !interactive,
        );
        _state.value = _state.value.copyWith(
          phase: SystemCalendarSyncPhase.error,
          errorMessage: '同步到系统日历失败，请检查权限后重试',
        );
      }
    } finally {
      _syncing = false;
      if (_pendingSync) {
        _pendingSync = false;
        if (_active && _state.value.settings.enabled) {
          _scheduleAutoSync();
        }
      }
    }
  }
}
