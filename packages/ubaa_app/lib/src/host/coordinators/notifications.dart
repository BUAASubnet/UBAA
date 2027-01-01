import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart'
    show Listenable, ValueListenable, ValueNotifier;
import 'package:ubaa_app/ubaa_app.dart';

/// 本地定时提醒排期与通知设置协调器。
///
/// 职责：
/// - 从 `LocalAccountStore`（`user.sqlite` `LocalOnly` 域）读写本设备当前账号的通知设置；
/// - 调用 Core `projectAccountLocalReminders` 覆盖全部 11 类本地提醒源；
/// - 执行同窗合并、锁屏脱敏与平台 Top-N 裁剪后同步到原生 `NotificationGateway`；
/// - 计算并对外发布 `SystemCalendarReminderPolicy`（本地提醒防双响 / OHOS CalendarKit 降级）；
/// - 锁定 `YgdkReminderSettings` 为唯一阳光打卡提醒开关；
/// - 桌面端或纯内存临时模式下安全降级为空操作。
final class NotificationCoordinator {
  NotificationCoordinator({
    required AppSession session,
    required NotificationGateway? gateway,
    required ValueListenable<AgendaLiveState> agendaLiveState,
    required ValueListenable<({String? owner, YgdkReminderSettings settings})>
    ygdkReminder,
    required Future<void> Function(bool enabled) setYgdkReminderEnabled,
    required bool Function() isDisposed,
    int? maxPendingOverride,
    Duration debounce = const Duration(seconds: 2),
  }) : _session = session,
       _auth = session.current,
       _gateway = session.current.accounts.ephemeral ? null : gateway,
       _ephemeral = session.current.accounts.ephemeral,
       _agendaLiveState = agendaLiveState,
       _ygdkReminder = ygdkReminder,
       _setYgdkReminderEnabled = setYgdkReminderEnabled,
       _isDisposed = isDisposed,
       _maxPending = maxPendingOverride ?? notificationPlatformPendingLimit(),
       _debounce = debounce,
       _sources = Listenable.merge([
         agendaLiveState,
         ygdkReminder,
         session.accountScope,
         session.store.scheduleTerms,
         session.store.scheduleWeeks,
         session.store.scheduleWeek,
         session.store.importedSchedule,
         session.store.homeTodos,
         session.store.ygdk,
         session.store.exams,
         session.store.spocAssignments,
         session.store.judgeSummaries,
         session.store.bykcChosen,
         session.store.cgyyOrders,
         session.store.reminderDynamicRevision,
       ]) {
    final initialSettings = _ephemeral
        ? const NotificationSettings()
        : _auth.accounts.initialNotificationSettings();
    final ygdkVisible = featureAudience(
      FeatureId.ygdk,
    ).matches(_session.accountScope.value);
    _state = ValueNotifier<NotificationState>(
      NotificationState(
        settings: initialSettings,
        supportedOnPlatform: _gateway != null,
        ephemeralDisabled: _ephemeral,
        ygdkVisible: ygdkVisible,
        ygdkReminder: ygdkReminder.value.owner == _auth.account.id
            ? ygdkReminder.value.settings
            : const YgdkReminderSettings(enabled: false),
      ),
    );
    _ygdkReminder.addListener(_onYgdkOrScopeChanged);
    _session.accountScope.addListener(_onYgdkOrScopeChanged);
    if (_gateway != null) {
      _sources.addListener(_onDataChanged);
    }
    unawaited(_initialize());
  }

  final AppSession _session;
  final AuthenticatedSession _auth;
  final NotificationGateway? _gateway;
  final bool _ephemeral;
  final ValueListenable<AgendaLiveState> _agendaLiveState;
  final ValueListenable<({String? owner, YgdkReminderSettings settings})>
  _ygdkReminder;
  final Future<void> Function(bool enabled) _setYgdkReminderEnabled;
  final bool Function() _isDisposed;
  final int _maxPending;
  final Duration _debounce;
  final Listenable _sources;

  late final ValueNotifier<NotificationState> _state;
  final ValueNotifier<SystemCalendarReminderPolicy> _calendarReminderPolicy =
      ValueNotifier<SystemCalendarReminderPolicy>(
        SystemCalendarReminderPolicy.none,
      );
  ValueListenable<SystemCalendarSyncState>? _calendarState;

  Timer? _debounceTimer;
  bool _initialized = false;
  bool _syncing = false;
  bool _pendingSync = false;
  bool _disposed = false;
  int _syncToken = 0;
  int? _sessionNotificationEpoch;

  bool get _active => !_disposed && !_isDisposed() && _auth.isActive;

  ValueListenable<NotificationState> get state => _state;
  ValueListenable<SystemCalendarReminderPolicy> get calendarReminderPolicy =>
      _calendarReminderPolicy;

  NotificationAccess get access => NotificationAccess(
    state: _state,
    requestPermission: requestPermission,
    setEnabled: setEnabled,
    updateSettings: updateSettings,
    setYgdkReminderEnabled: setYgdkReminderEnabled,
    resync: resync,
  );

  void attachCalendarState(ValueListenable<SystemCalendarSyncState> state) {
    if (_disposed || identical(_calendarState, state)) return;
    _calendarState?.removeListener(_onCalendarStateChanged);
    _calendarState = state;
    state.addListener(_onCalendarStateChanged);
    _recomputeCoordinationFlags();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _syncToken++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _calendarState?.removeListener(_onCalendarStateChanged);
    _calendarState = null;
    _ygdkReminder.removeListener(_onYgdkOrScopeChanged);
    _session.accountScope.removeListener(_onYgdkOrScopeChanged);
    if (_gateway != null) {
      _sources.removeListener(_onDataChanged);
    }
    _calendarReminderPolicy.dispose();
    _state.dispose();
  }

  Future<int> _ensureNotificationEpoch() async {
    final existing = _sessionNotificationEpoch;
    if (existing != null) return existing;
    if (_ephemeral) return _sessionNotificationEpoch = 1;
    try {
      final loaded = await _auth.accounts.readNotificationGeneration();
      return _sessionNotificationEpoch = loaded;
    } on Object {
      return 1;
    }
  }

  Future<void> _initialize() async {
    if (!_active) return;
    final token = _syncToken;

    NotificationSettings settings = _state.value.settings;
    if (!_ephemeral) {
      try {
        settings = await _auth.accounts.readNotificationSettings();
      } on Object {
        // 保持默认设置，不阻断启动。
      }
      if (!_active || token != _syncToken) return;
      await _ensureNotificationEpoch();
    }
    if (!_active || token != _syncToken) return;

    NotificationCapabilities capabilities =
        NotificationCapabilities.unsupported;
    var probeFailed = false;
    if (_gateway case final gateway?) {
      try {
        capabilities = await gateway.getCapabilities();
      } on Object {
        capabilities = NotificationCapabilities.unsupported;
        probeFailed = true;
      }
    }
    if (!_active || token != _syncToken) return;

    _initialized = true;
    _updateState(
      _state.value.copyWith(
        settings: settings,
        capabilities: capabilities,
        supportedOnPlatform: _gateway != null && capabilities.supported,
        capabilityProbeFailed: probeFailed,
        clearError: true,
      ),
    );
    if (settings.enabled && _gateway != null && !probeFailed) {
      _scheduleResync();
    }
  }

  void _onYgdkOrScopeChanged() {
    if (!_active) return;
    final ygdkVisible = featureAudience(
      FeatureId.ygdk,
    ).matches(_session.accountScope.value);
    final reminder = _ygdkReminder.value.owner == _auth.account.id
        ? _ygdkReminder.value.settings
        : const YgdkReminderSettings(enabled: false);
    if (_state.value.ygdkVisible != ygdkVisible ||
        _state.value.ygdkReminder != reminder) {
      _updateState(
        _state.value.copyWith(ygdkVisible: ygdkVisible, ygdkReminder: reminder),
      );
    }
  }

  void _onCalendarStateChanged() {
    if (!_active) return;
    _recomputeCoordinationFlags();
  }

  void _recomputeCoordinationFlags() {
    final current = _state.value;
    final calEnabled = _calendarState?.value.settings.enabled ?? false;
    final policy = computeSystemCalendarReminderPolicy(
      settings: current.settings,
      capabilities: current.capabilities,
    );
    if (_calendarReminderPolicy.value != policy) {
      _calendarReminderPolicy.value = policy;
    }
    final antiDoubleRing =
        current.settings.enabled &&
        calEnabled &&
        current.capabilities.nativeLocalSchedulingActive;
    final calendarFallback =
        current.settings.enabled &&
        current.capabilities.needsCalendarKitFallback;
    if (current.calendarSyncEnabled != calEnabled ||
        current.antiDoubleRingActive != antiDoubleRing ||
        current.calendarFallbackActive != calendarFallback) {
      _state.value = current.copyWith(
        calendarSyncEnabled: calEnabled,
        antiDoubleRingActive: antiDoubleRing,
        calendarFallbackActive: calendarFallback,
      );
    }
  }

  void _updateState(NotificationState next) {
    _state.value = next;
    _recomputeCoordinationFlags();
  }

  void _onDataChanged() {
    if (!_active || !_initialized || !_state.value.settings.enabled) return;
    _scheduleResync();
  }

  void _scheduleResync() {
    if (!_active || _gateway == null) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounce, () {
      _debounceTimer = null;
      if (_active && _state.value.settings.enabled) {
        unawaited(resync());
      }
    });
  }

  /// 应用恢复前台时重新探测权限状态并刷新本地定时排期。
  Future<void> onAppResumed() async {
    final gateway = _gateway;
    if (gateway == null || !_active || !_initialized) return;
    final token = _syncToken;
    NotificationCapabilities capabilities;
    try {
      capabilities = await gateway.getCapabilities();
    } on Object {
      return;
    }
    if (!_active || token != _syncToken) return;
    final changed =
        _state.value.capabilities != capabilities ||
        _state.value.capabilityProbeFailed;
    if (changed) {
      _updateState(
        _state.value.copyWith(
          capabilities: capabilities,
          supportedOnPlatform: capabilities.supported,
          capabilityProbeFailed: false,
        ),
      );
    }
    if (_state.value.settings.enabled) {
      await resync();
    }
  }

  Future<bool> requestPermission() async {
    final gateway = _gateway;
    if (gateway == null || !_active) return false;
    final token = ++_syncToken;
    var granted = false;
    try {
      granted = await gateway.requestPermission();
    } on Object {
      granted = false;
    }
    if (!_active || token != _syncToken) return false;
    NotificationCapabilities capabilities;
    try {
      capabilities = await gateway.getCapabilities();
    } on Object {
      capabilities = _state.value.capabilities;
    }
    if (!_active || token != _syncToken) return false;
    _updateState(
      _state.value.copyWith(
        capabilities: capabilities,
        supportedOnPlatform: capabilities.supported,
        capabilityProbeFailed: false,
        clearError: true,
      ),
    );
    if (granted && _state.value.settings.enabled) {
      await resync();
    }
    return granted;
  }

  Future<void> setEnabled(bool enabled) async {
    if (!_active || _ephemeral) return;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    final token = ++_syncToken;

    if (!enabled) {
      final next = _state.value.settings.copyWith(enabled: false);
      await _persistSettings(next);
      if (!_active || token != _syncToken) return;
      _updateState(
        _state.value.copyWith(
          settings: next,
          scheduledCount: 0,
          clearLastSyncedAt: true,
          clearError: true,
        ),
      );
      if (_gateway case final gateway?) {
        try {
          await gateway.cancelAll();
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
      return;
    }

    final gateway = _gateway;
    if (gateway != null) {
      var caps = _state.value.capabilities;
      if (caps.supported &&
          caps.permissionStatus == NotificationPermissionStatus.notDetermined) {
        try {
          await gateway.requestPermission();
          caps = await gateway.getCapabilities();
        } on Object {
          // 权限请求失败时仍保存开关并刷新最新能力态。
        }
      }
      if (!_active || token != _syncToken) return;
      final next = _state.value.settings.copyWith(enabled: true);
      await _persistSettings(next);
      if (!_active || token != _syncToken) return;
      _updateState(
        _state.value.copyWith(
          settings: next,
          capabilities: caps,
          supportedOnPlatform: caps.supported,
          capabilityProbeFailed: false,
          clearError: true,
        ),
      );
      await resync();
    }
  }

  Future<void> updateSettings(NotificationSettings next) async {
    if (!_active || _ephemeral) return;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    final token = ++_syncToken;
    await _persistSettings(next);
    if (!_active || token != _syncToken) return;
    _updateState(_state.value.copyWith(settings: next, clearError: true));
    if (next.enabled) {
      await resync();
    } else if (_gateway case final gateway?) {
      try {
        await gateway.cancelAll();
      } on Object {
        // 忽略关闭时的清理失败。
      }
    }
  }

  /// 通过唯一权威开关切换阳光打卡提醒，并立即触发本地提醒重排。
  Future<void> setYgdkReminderEnabled(bool enabled) async {
    if (!_active || _ephemeral) return;
    await _setYgdkReminderEnabled(enabled);
    if (!_active) return;
    if (_state.value.settings.enabled) {
      await resync();
    }
  }

  Future<void> _persistSettings(NotificationSettings settings) async {
    if (_ephemeral || _auth.accountKey.isEmpty) return;
    try {
      await _auth.trackWrite(_auth.accounts.saveNotificationSettings(settings));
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

  /// 立即从 Core 投影 11 类本地提醒并同步到原生通知通道。
  Future<void> resync() async {
    final gateway = _gateway;
    if (gateway == null || _ephemeral || !_active) return;
    if (_syncing) {
      _pendingSync = true;
      return;
    }
    final current = _state.value;
    if (!current.settings.enabled) {
      try {
        await gateway.cancelAll();
      } on Object {
        // 忽略取消失败。
      }
      return;
    }

    // 若设备不支持本地代理排期（例如 OHOS 无 ACL），清空遗留本地闹钟，交由系统日历降级承担。
    if (!current.capabilities.nativeLocalSchedulingActive) {
      try {
        await gateway.cancelAll();
      } on Object {
        // 忽略清理失败。
      }
      if (_active) {
        _updateState(
          _state.value.copyWith(
            syncing: false,
            scheduledCount: 0,
            clearError: true,
          ),
        );
      }
      return;
    }

    // 使用离线日程存储时，若尚未打开完成或打开失败，保留既有有效排期，绝不覆盖清空原生闹钟。
    final live = _agendaLiveState.value;
    if (_auth.agenda != null) {
      if (!live.ready ||
          live.failure != null ||
          live.service == null ||
          live.service!.accountId != _auth.account.id) {
        return;
      }
    } else if (live.failure != null) {
      return;
    }

    _syncing = true;
    final token = ++_syncToken;
    _updateState(_state.value.copyWith(syncing: true, clearError: true));

    try {
      final sessionEpoch = await _ensureNotificationEpoch();
      if (!_active || token != _syncToken) return;
      final now = clock.now();
      final today = agendaDay(campusDate(now));
      final endDay = today.add(
        const Duration(days: localReminderLookaheadDays),
      );
      final reminder = _ygdkReminder.value.owner == _auth.account.id
          ? _ygdkReminder.value.settings
          : const YgdkReminderSettings(enabled: false);
      final progress = _auth.store.ygdk.value.data?.data.summary;
      final weeks = _auth.store.scheduleWeeks.value.data?.data ?? const [];
      final week = homeWeekOn(weeks, today);
      final ygdkEnabled =
          reminder.enabled &&
          featureAudience(FeatureId.ygdk).matches(_session.accountScope.value);
      final route =
          _auth.store.scheduleTerms.value.data?.resolvedRoute ??
          ConnectionMode.direct;
      final query = AgendaQuery(
        route: route,
        term: live.term,
        from: agendaDate(today),
        to: agendaDate(endDay),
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
      final projected = await _auth.client.projectAccountLocalReminders(
        query: query,
        route: route,
      );
      if (!_active || token != _syncToken) return;

      final settings = _state.value.settings;
      final payloads = buildLocalReminderPayloads(
        items: projected,
        settings: settings,
        accountId: _auth.account.id,
        now: now,
        maxPending: _maxPending,
        generation: sessionEpoch,
      );
      await gateway.syncLocalReminders(
        accountId: _auth.account.id,
        hideDetailsOnLockScreen: settings.hideDetailsOnLockScreen,
        items: payloads,
      );
      if (!_active || token != _syncToken) return;
      _updateState(
        _state.value.copyWith(
          syncing: false,
          scheduledCount: payloads.length,
          lastSyncedAt: now,
          clearError: true,
        ),
      );
    } on AgendaException catch (error) {
      if (_active && token == _syncToken) {
        _updateState(
          _state.value.copyWith(
            syncing: false,
            errorMessage:
                error.failure == AgendaFailure.inactive ||
                    error.failure == AgendaFailure.superseded ||
                    error.failure == AgendaFailure.unavailable
                ? null
                : '同步本地定时提醒失败，请稍后重试',
            clearError:
                error.failure == AgendaFailure.inactive ||
                error.failure == AgendaFailure.superseded ||
                error.failure == AgendaFailure.unavailable,
          ),
        );
      }
    } on Object catch (error, stack) {
      if (_active && token == _syncToken) {
        _auth.diagnostics.capture(
          DiagnosticOperation.agenda,
          error,
          stack,
          background: true,
        );
        _updateState(
          _state.value.copyWith(
            syncing: false,
            errorMessage: '同步本地定时提醒失败，请稍后重试',
          ),
        );
      }
    } finally {
      _syncing = false;
      if (_pendingSync) {
        _pendingSync = false;
        if (_active && _state.value.settings.enabled) {
          _scheduleResync();
        }
      }
    }
  }
}
