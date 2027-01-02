import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart'
    show Listenable, ValueListenable, ValueNotifier, listEquals;
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeCachedDormitoryMeter, MeterKind, SeededGradeBaseline;

typedef _GrantBuildResult = ({Map<String, Object?>? grant, bool readFailed});

/// 本地定时提醒排期与通知设置协调器。
///
/// 职责：
/// - 从 `LocalAccountStore`（`user.sqlite` `LocalOnly` 域）读写本设备当前账号的通知设置；
/// - 调用 Core `projectAccountLocalReminders` 覆盖全部 11 类本地提醒源；
/// - 执行同窗合并与平台 Top-N 裁剪后同步到原生 `NotificationGateway`；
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
    this.beforeBackgroundSync,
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
       ]),
       _backgroundSources = Listenable.merge([
         session.current.backgroundGrantRevision,
         session.store.dormitoryBindingRevision,
       ]) {
    final ygdkVisible = featureAudience(
      FeatureId.ygdk,
    ).matches(_session.accountScope.value);
    _state = ValueNotifier<NotificationState>(
      NotificationState(
        supportedOnPlatform: _gateway != null,
        ephemeralDisabled: _ephemeral,
        ssoCredentialInvalidated: !_ephemeral && !_auth.autoLoginAllowed,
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
      _backgroundSources.addListener(_onBackgroundSourceChanged);
      _auth.onRevokeSso = _handleRevokeSso;
    }
    if (!_ephemeral) _auth.accounts.onMailSecretChanged = _onMailChanged;
    _initialReads = _loadInitialPreferences();
    unawaited(_initialize());
  }

  static const int defaultBackgroundPollIntervalMinutes = 30;

  final Future<void> Function()? beforeBackgroundSync;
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
  final Listenable _backgroundSources;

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
  Future<void>? _bgLoop;
  int _bgRequestSeq = 0;
  int _bgCompletedSeq = 0;
  bool _pendingBgForceRevoke = false;
  bool _pendingBgClearForeignActive = false;
  Completer<void>? _bgWaiter;
  bool _backgroundGrantActive = false;
  bool _backgroundGrantReconciled = false;
  bool _backgroundGrantMayContainSso = false;
  bool _pendingSsoRevoke = false;
  String? _lastBackgroundGrantSignature;
  bool get _settingsLoadFailed => _state.value.settingsLoadFailed;
  late final Future<void> _initialReads;
  bool _mutedReadFailed = false;
  Future<void> _mailWrites = Future.value();
  bool _pendingScopeReduction = false;
  bool _disposed = false;
  int _syncToken = 0;
  int _settingsToken = 0;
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
    muteMailSender: _muteMailSender,
    unmuteMailSender: (raw) {
      final address = normalizeMutedSenderAddress(raw);
      return _editMutedSenders(
        (current) => current.where((item) => item != address),
      );
    },
    setMailMutedSenders: (addresses) => _editMutedSenders((_) => addresses),
    dismissNotifPermission: () =>
        _dismissHint(_auth.accounts.dismissNotifPermission),
    dismissCloudSyncNudge: () =>
        _dismissHint(_auth.accounts.dismissCloudSyncNudge),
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
    _settingsToken++;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    final waiter = _bgWaiter;
    _bgWaiter = null;
    waiter?.complete();
    _calendarState?.removeListener(_onCalendarStateChanged);
    _calendarState = null;
    _ygdkReminder.removeListener(_onYgdkOrScopeChanged);
    _session.accountScope.removeListener(_onYgdkOrScopeChanged);
    if (_gateway != null) {
      _sources.removeListener(_onDataChanged);
      _backgroundSources.removeListener(_onBackgroundSourceChanged);
      if (_auth.onRevokeSso == _handleRevokeSso) _auth.onRevokeSso = null;
    }
    if (_auth.accounts.onMailSecretChanged == _onMailChanged) {
      _auth.accounts.onMailSecretChanged = null;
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

  Future<void> _loadInitialPreferences() async {
    if (_ephemeral) return;
    await Future.wait([_readSettings(), _readMutedSenders(), _readHints()]);
  }

  Future<void> _readSettings() async {
    try {
      final stored = await _auth.accounts.readNotificationSettings();
      if (_active) {
        _updateState(
          _state.value.copyWith(
            settings: stored,
            settingsLoadFailed: false,
            clearError: true,
          ),
        );
      }
    } on Object {
      if (_active) {
        _updateState(
          _state.value.copyWith(
            settingsLoadFailed: true,
            errorMessage: '读取通知设置失败，请稍后重试',
          ),
        );
      }
    }
  }

  Future<void> _readHints() async {
    try {
      final hints = await _auth.accounts.readOnboardingHints();
      if (_active) _state.value = _state.value.copyWith(onboardingHints: hints);
    } on Object {
      // 未读到关闭记录时暂不展示提示。
    }
  }

  Future<void> _dismissHint(Future<void> Function() dismiss) async {
    if (!_active || _ephemeral) return;
    await _auth.trackWrite(dismiss());
    if (_active) await _readHints();
  }

  Future<void> _readMutedSenders() async {
    try {
      final senders = await _auth.accounts.readMailMutedSenders();
      if (!_active) return;
      _mutedReadFailed = false;
      if (!listEquals(senders, _state.value.mailMutedSenders)) {
        _state.value = _state.value.copyWith(mailMutedSenders: senders);
      }
    } on Object {
      _mutedReadFailed = true;
    }
  }

  void _onMailChanged() {
    if (!_active) return;
    unawaited(_readMutedSenders().then((_) => _onBackgroundSourceChanged()));
  }

  Future<bool> _muteMailSender(String raw) {
    final write = _mailWrites.then((_) async {
      await _initialReads;
      if (!_active || _ephemeral) return false;
      if (_mutedReadFailed) await _readMutedSenders();
      if (!_active) return false;
      if (_mutedReadFailed) throw StateError('读取静音发件人失败');
      final address = normalizeMutedSenderAddress(raw);
      if (address == null) return false;
      final current = _state.value.mailMutedSenders;
      if (current.contains(address)) return true;
      if (current.length >= 200) return false;
      final next = List<String>.unmodifiable([...current, address]);
      await _auth.trackWrite(_auth.accounts.saveMailMutedSenders(next));
      if (!_active) return false;
      _state.value = _state.value.copyWith(mailMutedSenders: next);
      if (_state.value.enabled && _state.value.settings.mailEnabled) {
        await _syncBackgroundGrant();
      }
      return true;
    });
    _mailWrites = write.then<void>((_) {}, onError: (Object _) {});
    return write;
  }

  Future<void> _editMutedSenders(Iterable<String> Function(List<String>) edit) {
    final write = _mailWrites.then((_) async {
      await _initialReads;
      if (!_active || _ephemeral) return;
      if (_mutedReadFailed) await _readMutedSenders();
      if (!_active) return;
      if (_mutedReadFailed) throw StateError('读取静音发件人失败');
      final current = _state.value.mailMutedSenders;
      final next = normalizeMailMutedSenders(edit(current));
      if (listEquals(current, next)) return;
      await _auth.trackWrite(_auth.accounts.saveMailMutedSenders(next));
      if (!_active) return;
      _state.value = _state.value.copyWith(mailMutedSenders: next);
      if (_state.value.enabled && _state.value.settings.mailEnabled) {
        await _syncBackgroundGrant();
      }
    });
    _mailWrites = write.catchError((Object _) {});
    return write;
  }

  Future<void> _initialize() async {
    await _initialReads;
    if (!_active) return;
    final gateway = _gateway;
    if (gateway == null) {
      _initialized = true;
      return;
    }
    var caps = NotificationCapabilities.unsupported;
    var probeFailed = false;
    try {
      caps = await gateway.getCapabilities();
    } on Object {
      probeFailed = true;
    }
    if (!_active) return;
    if (_state.value.enabled &&
        caps.supported &&
        caps.permissionStatus == NotificationPermissionStatus.notDetermined) {
      try {
        final first = await _auth.trackWrite(
          _auth.accounts.markNotificationPermissionPrompted(),
        );
        if (!_active) return;
        if (first && _state.value.enabled) {
          await gateway.requestPermission();
          if (!_active) return;
          caps = await gateway.getCapabilities();
        }
      } on Object {
        // 未能记录询问状态时跳过自动弹窗，用户仍可手动授权。
      }
    }
    if (!_active) return;
    _initialized = true;
    _updateState(
      _state.value.copyWith(
        capabilities: caps,
        supportedOnPlatform: caps.supported,
        capabilityProbeFailed: probeFailed,
      ),
    );
    if (probeFailed || _settingsLoadFailed) return;
    if (_state.value.enabled) _scheduleResync();
    if (caps.supportsBackgroundPoll) {
      await _syncBackgroundGrant(forceRevoke: true, clearForeignActive: true);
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
    final policy = !current.enabled
        ? SystemCalendarReminderPolicy.none
        : computeSystemCalendarReminderPolicy(
            settings: current.settings,
            capabilities: current.capabilities,
          );
    if (_calendarReminderPolicy.value != policy) {
      _calendarReminderPolicy.value = policy;
    }
    final antiDoubleRing =
        current.enabled &&
        calEnabled &&
        current.capabilities.nativeLocalSchedulingActive;
    final calendarFallback =
        current.enabled && current.capabilities.calendarFallbackActive;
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
    if (!_active || !_initialized || !_state.value.enabled) return;
    _scheduleResync();
  }

  void _syncSsoCredentialInvalidated({bool forceInvalidated = false}) {
    final invalidated =
        forceInvalidated || (!_ephemeral && !_auth.autoLoginAllowed);
    if (_state.value.ssoCredentialInvalidated != invalidated) {
      _updateState(
        _state.value.copyWith(ssoCredentialInvalidated: invalidated),
      );
    }
  }

  void _onBackgroundSourceChanged() {
    if (!_active ||
        !_initialized ||
        _ephemeral ||
        _gateway == null ||
        !_state.value.capabilities.supportsBackgroundPoll) {
      return;
    }
    if (_auth.autoLoginAllowed && !_pendingSsoRevoke) {
      _syncSsoCredentialInvalidated();
    } else if (!_auth.autoLoginAllowed) {
      _syncSsoCredentialInvalidated();
    }
    if (!_state.value.enabled) {
      if (!_settingsLoadFailed &&
          (_backgroundGrantActive || !_backgroundGrantReconciled)) {
        unawaited(_syncBackgroundGrant(forceRevoke: true));
      }
      return;
    }
    unawaited(_syncBackgroundGrant(forceRevoke: true));
  }

  void _scheduleResync() {
    if (!_active || _gateway == null) return;
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounce, () {
      _debounceTimer = null;
      if (_active && _state.value.enabled) {
        unawaited(resync());
      }
    });
  }

  /// 应用恢复前台时重新探测权限状态并刷新本地定时排期。
  Future<void> onAppResumed() async {
    final gateway = _gateway;
    if (!_active || !_initialized) return;
    if (_settingsLoadFailed) await _readSettings();
    if (gateway == null || !_active || _settingsLoadFailed) return;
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
    if (_state.value.enabled) {
      await _syncBackgroundGrant();
      await resync();
    } else if (!_settingsLoadFailed &&
        capabilities.supportsBackgroundPoll &&
        (_backgroundGrantActive || !_backgroundGrantReconciled)) {
      await _syncBackgroundGrant(forceRevoke: true, clearForeignActive: true);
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
    if (granted && _state.value.enabled) {
      await _syncBackgroundGrant();
      await resync();
    }
    return granted;
  }

  Future<void> setEnabled(bool enabled) async {
    await _initialReads;
    if (!_active || _ephemeral) return;
    if (_settingsLoadFailed) await _readSettings();
    if (!_active || _settingsLoadFailed) return;
    await _applySettings(
      _state.value.settings.copyWith(enabled: enabled),
      request: enabled,
    );
  }

  Future<void> updateSettings(NotificationSettings next) async {
    final previous = _state.value.settings;
    await _initialReads;
    if (!_active || _ephemeral) return;
    if (_settingsLoadFailed) await _readSettings();
    if (!_active || _settingsLoadFailed) return;
    if (previous != _state.value.settings) {
      // 读取恢复后只应用用户刚编辑的字段，保留其余已保存的开关。
      final before = previous.toJson();
      next = NotificationSettings.fromJson({
        ..._state.value.settings.toJson(),
        for (final e in next.toJson().entries)
          if (e.value != before[e.key]) e.key: e.value,
      });
    }
    await _applySettings(next);
  }

  Future<void> _applySettings(
    NotificationSettings next, {
    bool request = false,
  }) async {
    final settingsToken = ++_settingsToken;
    final gateway = _gateway;
    final previous = _state.value.settings;
    final caps = _state.value.capabilities;
    NotificationCapabilities? updatedCaps;
    if (request &&
        gateway != null &&
        caps.supported &&
        caps.permissionStatus == NotificationPermissionStatus.notDetermined) {
      try {
        await gateway.requestPermission();
        updatedCaps = await gateway.getCapabilities();
      } on Object {
        // 系统授权失败时仍保存用户偏好。
      }
    }
    if (!_active || settingsToken != _settingsToken) return;
    await _persistSettings(next);
    if (!_active || settingsToken != _settingsToken) return;
    _debounceTimer?.cancel();
    _syncToken++;
    _pendingScopeReduction |=
        !next.enabled ||
        previous.mailEnabled && !next.mailEnabled ||
        previous.dormitoryEnabled && !next.dormitoryEnabled ||
        previous.ssoUpdatesEnabled && !next.ssoUpdatesEnabled;
    _updateState(
      _state.value.copyWith(
        settings: next,
        capabilities: updatedCaps,
        syncing: false,
        scheduledCount: next.enabled ? null : 0,
        clearLastSyncedAt: !next.enabled,
        clearError: true,
      ),
    );
    if (gateway == null) return;
    await _syncBackgroundGrant(forceRevoke: _pendingScopeReduction);
    if (!_active || settingsToken != _settingsToken) return;
    if (next.enabled) {
      await resync();
    } else {
      await gateway.cancelAll();
    }
  }

  /// 通过唯一权威开关切换阳光打卡提醒，并立即触发本地提醒重排。
  Future<void> setYgdkReminderEnabled(bool enabled) async {
    if (!_active || _ephemeral) return;
    await _setYgdkReminderEnabled(enabled);
    if (!_active) return;
    if (_state.value.enabled) {
      await _syncBackgroundGrant();
      await resync();
    }
  }

  Future<void> _persistSettings(NotificationSettings settings) async {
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
        _updateState(_state.value.copyWith(errorMessage: '保存通知设置失败，请稍后重试'));
      }
      rethrow;
    }
  }

  /// 立即从 Core 投影 11 类本地提醒并同步到原生通知通道。
  Future<void> resync() async {
    final gateway = _gateway;
    if (gateway == null ||
        _ephemeral ||
        !_active ||
        !_initialized ||
        _settingsLoadFailed) {
      return;
    }
    if (_syncing) {
      _pendingSync = true;
      return;
    }
    final current = _state.value;
    if (!current.enabled) {
      try {
        await gateway.cancelAll();
      } on Object {
        // 忽略取消失败。
      }
      return;
    }

    // 无代理提醒权限时保留通知中心内已投递的邮件和校园动态。
    if (!current.capabilities.nativeLocalSchedulingActive) {
      if (current.capabilities.supportsAgentReminder) {
        await gateway.cancelAll();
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
      final published = await gateway.syncLocalReminders(
        accountId: _auth.account.id,
        items: payloads,
      );
      if (!_active || token != _syncToken) return;
      final clampedPublished = published.clamp(0, payloads.length);
      final errorMessage =
          payloads.isNotEmpty && clampedPublished < payloads.length
          ? (clampedPublished == 0
                ? '系统提醒排期失败，请检查系统提醒权限'
                : '部分提醒排期失败（已排期 $clampedPublished/${payloads.length} 条）')
          : null;
      _updateState(
        _state.value.copyWith(
          syncing: false,
          scheduledCount: clampedPublished,
          lastSyncedAt: now,
          errorMessage: errorMessage,
          clearError: errorMessage == null,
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
        if (_active && _state.value.enabled) {
          _scheduleResync();
        }
      }
    }
  }

  /// 当 `l0b_invalid_credentials` 清除 `school_cred.<id>` 时，立即从后台授权包剥离 SSO 凭据或撤销授权。
  Future<void> _handleRevokeSso() async {
    if (!_active || _ephemeral) return;
    _pendingSsoRevoke = true;
    _syncSsoCredentialInvalidated(forceInvalidated: true);
    await _syncBackgroundGrant(forceRevoke: true);
  }

  /// 同步或撤销原生后台轮询授权包（`NotificationGrant` 契约）。
  Future<void> _syncBackgroundGrant({
    bool forceRevoke = false,
    bool clearForeignActive = false,
  }) async {
    final gateway = _gateway;
    if (gateway == null || _ephemeral || !_active) return;
    if (!_pendingSsoRevoke &&
        !_pendingScopeReduction &&
        (!_initialized ||
            _settingsLoadFailed ||
            !_state.value.capabilities.supportsBackgroundPoll)) {
      return;
    }
    final targetSeq = ++_bgRequestSeq;
    _pendingBgForceRevoke = _pendingBgForceRevoke || forceRevoke;
    _pendingBgClearForeignActive =
        _pendingBgClearForeignActive || clearForeignActive;
    _bgLoop ??= _drainBackgroundGrantLoop(gateway);
    while (_bgCompletedSeq < targetSeq && _active) {
      final waiter = _bgWaiter ??= Completer<void>();
      await waiter.future;
    }
  }

  Future<void> _drainBackgroundGrantLoop(NotificationGateway gateway) async {
    try {
      while (_active && _bgCompletedSeq < _bgRequestSeq) {
        final batchSeq = _bgRequestSeq;
        final forceRevoke = _pendingBgForceRevoke;
        final clearForeignActive = _pendingBgClearForeignActive;
        _pendingBgForceRevoke = false;
        _pendingBgClearForeignActive = false;
        try {
          await _syncBackgroundGrantOnce(
            gateway,
            batchSeq: batchSeq,
            forceRevoke: forceRevoke,
            clearForeignActive: clearForeignActive,
          );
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
        if (_bgRequestSeq != batchSeq) {
          _pendingBgClearForeignActive |= clearForeignActive;
          _pendingBgForceRevoke |= forceRevoke;
          continue;
        }
        _bgCompletedSeq = batchSeq;
        final waiter = _bgWaiter;
        _bgWaiter = null;
        waiter?.complete();
      }
    } finally {
      _bgLoop = null;
      final waiter = _bgWaiter;
      _bgWaiter = null;
      waiter?.complete();
    }
  }

  Future<void> _syncBackgroundGrantOnce(
    NotificationGateway gateway, {
    required int batchSeq,
    required bool forceRevoke,
    required bool clearForeignActive,
  }) async {
    await beforeBackgroundSync?.call();
    if (!_active || _bgRequestSeq != batchSeq) return;
    final settings = _state.value.settings;
    final wantsBackground =
        _state.value.enabled &&
        _state.value.capabilities.supportsBackgroundPoll &&
        _state.value.capabilities.permissionGranted &&
        (settings.mailEnabled ||
            settings.dormitoryEnabled ||
            settings.ssoUpdatesEnabled);
    final shouldRevoke =
        _backgroundGrantActive ||
        _pendingScopeReduction ||
        forceRevoke ||
        _pendingSsoRevoke ||
        !_backgroundGrantReconciled;
    if (!wantsBackground) {
      if (shouldRevoke) {
        await _revokeBackgroundGrant(
          gateway,
          clearForeignActive: clearForeignActive,
        );
      }
      return;
    }

    final mailResult = settings.mailEnabled
        ? await _buildMailPollGrant()
        : (grant: null, readFailed: false);
    if (!_active ||
        _state.value.settings != settings ||
        _bgRequestSeq != batchSeq) {
      return;
    }
    final dormitoryResult = settings.dormitoryEnabled
        ? await _buildDormitoryPollGrant(settings.dormitoryLowThreshold)
        : (grant: null, readFailed: false);
    if (!_active ||
        _state.value.settings != settings ||
        _bgRequestSeq != batchSeq) {
      return;
    }
    final ssoResult = settings.ssoUpdatesEnabled
        ? await _buildSsoPollGrant()
        : (grant: null, readFailed: false);
    if (!_active ||
        _state.value.settings != settings ||
        _bgRequestSeq != batchSeq) {
      return;
    }

    final hasReadFailure =
        mailResult.readFailed ||
        dormitoryResult.readFailed ||
        ssoResult.readFailed;
    final mayHaveSsoOnDisk =
        _pendingSsoRevoke ||
        _backgroundGrantMayContainSso ||
        !_backgroundGrantReconciled;
    final mustStripSso =
        (_pendingSsoRevoke || !_auth.autoLoginAllowed) && mayHaveSsoOnDisk;

    // 普通刷新保留旧授权。主动缩小授权时只保留能安全重建的来源。
    if (hasReadFailure && !mustStripSso && !_pendingScopeReduction) {
      _lastBackgroundGrantSignature = null;
      return;
    }
    if (hasReadFailure || mustStripSso) {
      _lastBackgroundGrantSignature = null;
    }

    final mailGrant = mailResult.readFailed ? null : mailResult.grant;
    final dormitoryGrant = dormitoryResult.readFailed
        ? null
        : dormitoryResult.grant;
    final ssoGrant = (mustStripSso || ssoResult.readFailed)
        ? null
        : ssoResult.grant;
    if (mailGrant == null && dormitoryGrant == null && ssoGrant == null) {
      if (shouldRevoke || mustStripSso) {
        await _revokeBackgroundGrant(
          gateway,
          clearForeignActive: clearForeignActive,
        );
      }
      return;
    }

    try {
      await _publishGrant(
        gateway,
        batchSeq,
        settings,
        mailGrant,
        dormitoryGrant,
        ssoGrant,
        hasReadFailure,
      );
    } on Object {
      if (_active &&
          batchSeq == _bgRequestSeq &&
          (_pendingScopeReduction || mustStripSso)) {
        await _revokeBackgroundGrant(
          gateway,
          clearForeignActive: clearForeignActive,
        );
      }
      rethrow;
    }
  }

  Future<void> _publishGrant(
    NotificationGateway gateway,
    int batchSeq,
    NotificationSettings settings,
    Map<String, Object?>? mailGrant,
    Map<String, Object?>? dormitoryGrant,
    Map<String, Object?>? ssoGrant,
    bool hasReadFailure,
  ) async {
    final dbKey = await _auth.trackWrite(
      _auth.accounts.secrets.readOrCreateNotificationKeyBase64(),
    );
    if (!_active ||
        _state.value.settings != settings ||
        _bgRequestSeq != batchSeq) {
      return;
    }

    final canonical = <String, Object?>{
      'version': 1,
      'account_id': _auth.account.id,
      'notifications_db_key': dbKey,
      'mail': mailGrant,
      'dormitory': dormitoryGrant,
      'sso': ssoGrant,
    };
    // 仅在内存中保存 SHA-256 去重摘要，避免长期保留明文密码与数据库密钥副本。
    final signature = sha256
        .convert(utf8.encode(jsonEncode(canonical)))
        .toString();
    if (!hasReadFailure &&
        !_pendingSsoRevoke &&
        !_pendingScopeReduction &&
        _backgroundGrantActive &&
        _lastBackgroundGrantSignature == signature) {
      return;
    }

    // 后台授权代次独立存储于 notifications.grant_generation，不污染本地提醒会话代次。
    final generation = await _auth.accounts.bumpBackgroundGrantGeneration();
    if (!_active ||
        _state.value.settings != settings ||
        _bgRequestSeq != batchSeq) {
      return;
    }

    final payload = {...canonical, 'grant_generation': generation};
    final scheduled = await gateway.syncBackgroundGrant(
      accountId: _auth.account.id,
      configDir: _session.configDir,
      grantJson: jsonEncode(payload),
      enabled: true,
      intervalMinutes: defaultBackgroundPollIntervalMinutes,
    );
    if (!_active) return;
    _backgroundGrantActive = true;
    _backgroundGrantReconciled = true;
    _backgroundGrantMayContainSso = ssoGrant != null;
    if (_bgRequestSeq == batchSeq) {
      _pendingSsoRevoke = false;
      _pendingScopeReduction = false;
    }
    _syncSsoCredentialInvalidated();
    // 原生任务调度未成功或本次因相邻源临时失败降级剥离 SSO 时不缓存去重摘要，以便下次恢复前台自动补齐。
    _lastBackgroundGrantSignature = (scheduled && !hasReadFailure)
        ? signature
        : null;
  }

  Future<void> _revokeBackgroundGrant(
    NotificationGateway gateway, {
    bool clearForeignActive = false,
  }) async {
    await gateway.revokeBackgroundGrant(
      accountId: _auth.account.id,
      configDir: _session.configDir,
      clearForeignActive: clearForeignActive,
    );
    if (!_active) return;
    _pendingSsoRevoke = false;
    _pendingScopeReduction = false;
    _backgroundGrantMayContainSso = false;
    _syncSsoCredentialInvalidated();
    try {
      await _auth.accounts.clearNotificationKey(_auth.account.id);
    } on Object {
      // 密钥轮换清理失败不阻断撤销状态更新。
    }
    _backgroundGrantActive = false;
    _backgroundGrantReconciled = true;
    _lastBackgroundGrantSignature = null;
  }

  Future<_GrantBuildResult> _buildMailPollGrant() async {
    if (_mutedReadFailed) await _readMutedSenders();
    if (_mutedReadFailed || !_active) return (grant: null, readFailed: true);
    final store = _auth.mailCredentials;
    if (store == null) return (grant: null, readFailed: false);
    final MailCredential? cred;
    try {
      cred = await store.readMail();
    } on Object {
      return (grant: null, readFailed: true);
    }
    if (cred == null || !_active) return (grant: null, readFailed: false);
    final int dbEpoch;
    try {
      dbEpoch = await _auth.accounts.mailBindingEpoch();
    } on Object {
      return (grant: null, readFailed: true);
    }
    final coreEpoch = _auth.activeMailBindingEpoch ?? 0;
    final effectiveEpoch = dbEpoch > coreEpoch
        ? dbEpoch
        : (coreEpoch > 0 ? coreEpoch : 1);
    final selfAddresses = <String>[cred.email, ...cred.aliases];
    return (
      grant: <String, Object?>{
        'email': cred.email,
        'password': cred.password,
        'self_addresses': selfAddresses,
        'muted_senders': _state.value.mailMutedSenders,
        'mail_binding_epoch': effectiveEpoch,
        'enabled': true,
      },
      readFailed: false,
    );
  }

  Future<_GrantBuildResult> _buildDormitoryPollGrant(
    double lowThresholdKwh,
  ) async {
    final List<BridgeCachedDormitoryMeter> meters;
    try {
      meters = await _auth.client.readCachedDormitoryMeters();
    } on Object {
      return (grant: null, readFailed: true);
    }
    if (meters.isEmpty || !_active) return (grant: null, readFailed: false);
    final byKind = <MeterKind, BridgeCachedDormitoryMeter>{};
    final seenMeterIds = <(String, int)>{};
    for (final meter in meters) {
      if (meter.id <= 0 || meter.address.trim().isEmpty) continue;
      if (byKind.containsKey(meter.kind)) continue;
      if (!seenMeterIds.add((meter.source, meter.id))) continue;
      byKind[meter.kind] = meter;
    }
    if (byKind.isEmpty) return (grant: null, readFailed: false);
    final selected = byKind.values.toList()
      ..sort((a, b) => a.kind.index.compareTo(b.kind.index));
    final boundAtEpochMs = selected
        .map((m) => m.boundAtEpochMs)
        .reduce(math.min);
    return (
      grant: <String, Object?>{
        'bindings': [
          for (final meter in selected)
            <String, Object?>{
              'source': meter.source,
              'id': meter.id,
              'kind': switch (meter.kind) {
                MeterKind.airConditioning => 'air_conditioning',
                MeterKind.lighting => 'lighting',
              },
              'address': meter.address,
            },
        ],
        'low_threshold_kwh': lowThresholdKwh,
        'bound_at_epoch_ms': boundAtEpochMs,
        'enabled': true,
      },
      readFailed: false,
    );
  }

  /// 满足两项前提（有效 `school_cred.<id>` 且非临时/未失效 + `ssoUpdatesEnabled` 开启）时构造 `SsoPollGrant`。
  Future<_GrantBuildResult> _buildSsoPollGrant() async {
    if (_ephemeral || !_auth.autoLoginAllowed) {
      return (grant: null, readFailed: false);
    }
    final username = _auth.account.username.trim();
    if (username.isEmpty) return (grant: null, readFailed: false);
    final String? password;
    try {
      password = await _auth.accounts.schoolPassword(_auth.account.id);
    } on Object {
      return (grant: null, readFailed: true);
    }
    if (!_active || password == null || password.isEmpty) {
      return (grant: null, readFailed: false);
    }
    final List<SeededGradeBaseline> baselines;
    try {
      baselines = await _auth.client.listGradeScoreBaselines();
    } on Object {
      return (grant: null, readFailed: true);
    }
    if (!_active) return (grant: null, readFailed: false);
    return (
      grant: <String, Object?>{
        'enabled': true,
        'username': username,
        'password': password,
        'grades_enabled': true,
        'coursework_enabled': true,
        'allow_ocr': true,
        'campus_preference':
            _session.accountScope.value.campusPreference.wireName,
        'seed_grade_baselines': [
          for (final seeded in baselines)
            <String, Object?>{
              'degree': switch (seeded.degree) {
                GradeBaselineDegree.undergraduate => 'undergraduate',
                GradeBaselineDegree.graduate => 'graduate',
              },
              'baseline': <String, Object?>{
                'term_code': seeded.baseline.termCode,
                'term_name': seeded.baseline.termName,
                'scores': [
                  for (final entry in seeded.baseline.scores)
                    <String, Object?>{
                      'key': entry.key,
                      'course_name': entry.courseName,
                      'course_code': entry.courseCode,
                      'score': entry.score,
                    },
                ],
              },
            },
        ],
      },
      readFailed: false,
    );
  }
}
