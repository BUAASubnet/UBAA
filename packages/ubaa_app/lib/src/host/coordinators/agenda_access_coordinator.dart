import 'dart:async';

import 'package:flutter/foundation.dart'
    show ValueNotifier, ValueListenable, VoidCallback;
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart'
    show AgendaFileSaver, DiagnosticOperation;
import 'package:ubaa_app/ui.dart';

import '../session_bindings.dart';

/// 管理当前账号的离线日程服务、打开状态和页面接线。
final class HostAgendaAccess {
  HostAgendaAccess(
    this._session,
    this._bindings,
    this._fileSaver, {
    SystemCalendarSyncAccess? Function()? systemCalendar,
    YgdkReminderSettings? Function()? reminder,
    ValueListenable<Object?>? reminderListenable,
  }) : _systemCalendar = systemCalendar,
       _reminder = reminder,
       _reminderListenable = reminderListenable {
    final service = _session.agenda;
    if (service == null) return;
    service.onFailure = (error, stack) {
      if (!_active ||
          error is AgendaException &&
              (error.failure == AgendaFailure.inactive ||
                  error.failure == AgendaFailure.superseded))
        return;
      _session.diagnostics.capture(
        DiagnosticOperation.agenda,
        error,
        stack,
        background: true,
      );
    };
    service.onRecoverAuth = (_, _, _) => _bindings.recoverAuthForAgendaSync();
    _agendaLiveState.addListener(_schedulePrewarm);
    _reminderListenable?.addListener(_schedulePrewarm);
    unawaited(_open(service));
  }

  final AuthenticatedSession _session;
  final HostSessionBindings _bindings;
  final AgendaFileSaver Function() _fileSaver;
  final SystemCalendarSyncAccess? Function()? _systemCalendar;
  final YgdkReminderSettings? Function()? _reminder;
  final ValueListenable<Object?>? _reminderListenable;
  bool get _active => !_disposed && _session.isActive;
  final ValueNotifier<
    ({AgendaService? service, AgendaFailure? failure, bool ready, int revision})
  >
  _agendaState =
      ValueNotifier<
        ({
          AgendaService? service,
          AgendaFailure? failure,
          bool ready,
          int revision,
        })
      >((service: null, failure: null, ready: false, revision: 0));
  late final ComputedListenable<AgendaLiveState> _agendaLiveState =
      ComputedListenable<AgendaLiveState>(
        dependencies: [
          _agendaState,
          _bindings.agendaRevision,
          _session.store.scheduleTerms,
          _session.store.scheduleWeeks,
          _session.store.importedSchedule,
        ],
        compute: () {
          final agenda = _agendaState.value;
          return AgendaLiveState(
            service: agenda.service,
            failure: agenda.failure,
            ready: agenda.ready,
            term: _session.store.currentAgendaTerm,
            revision: agenda.revision + _bindings.agendaRevision.value,
          );
        },
      );

  AgendaPreloadSnapshot? _preloaded;
  bool _prewarmConsumed = false;
  bool _prewarmScheduled = false;
  int _prewarmToken = 0;

  ValueListenable<AgendaLiveState> get liveState => _agendaLiveState;
  int get agendaEpoch => _agendaState.value.revision;
  bool _disposed = false;

  void dispose() {
    _disposed = true;
    _preloaded = null;
    _agendaLiveState.removeListener(_schedulePrewarm);
    _reminderListenable?.removeListener(_schedulePrewarm);
    _agendaLiveState.dispose();
    _agendaState.dispose();
  }

  void _schedulePrewarm() {
    if (!_active || _prewarmConsumed || _prewarmScheduled) return;
    _prewarmScheduled = true;
    scheduleMicrotask(() {
      _prewarmScheduled = false;
      if (_active && !_prewarmConsumed) {
        unawaited(_prewarm());
      }
    });
  }

  Future<void> _prewarm() async {
    final live = _agendaLiveState.value;
    final service = live.service;
    final accountId = service?.accountId;
    if (!_active || _prewarmConsumed || service == null || accountId == null) {
      return;
    }
    final token = ++_prewarmToken;
    final generation = service.accountGeneration;
    final term = live.term;
    final queryNow = _session.store.currentTimestamp();
    final day = agendaDay(queryNow);
    final window = agendaDefaultListQueryWindow(day, adjustMidnight: true);
    final reminder = _reminder?.call();
    final allowYgdk = featureAudience(
      FeatureId.ygdk,
    ).matches(_session.store.accountScopeSnapshot);
    final ygdkEnabled = allowYgdk && (reminder?.enabled ?? false);
    final ygdkTermDone = allowYgdk && reminder?.termDoneKey == term;
    try {
      final value = await service.query(
        AgendaQuery(
          route: ConnectionMode.direct,
          term: term,
          from: agendaDate(window.start),
          to: agendaDate(window.end),
          now: agendaTime(queryNow),
          includeHidden: true,
          ygdkEnabled: ygdkEnabled,
          ygdkWeekDone: false,
          ygdkTermDone: ygdkTermDone,
        ),
      );
      if (!_active ||
          _prewarmConsumed ||
          token != _prewarmToken ||
          service.accountId != accountId ||
          service.accountGeneration != generation ||
          _agendaLiveState.value.term != term) {
        return;
      }
      _preloaded = AgendaPreloadSnapshot(
        accountId: accountId,
        accountGeneration: generation,
        term: term,
        day: day,
        start: window.start,
        end: window.end,
        ygdkEnabled: ygdkEnabled,
        ygdkTermDone: ygdkTermDone,
        loadedAt: queryNow,
        result: value,
      );
    } on Object {
      // 预热失败不影响首次打开日程页时的兜底查询。
    }
  }

  AgendaPreloadSnapshot? _takePreloadedSnapshot() {
    _prewarmConsumed = true;
    final snapshot = _preloaded;
    _preloaded = null;
    return snapshot;
  }

  Future<void> _open(AgendaService service) async {
    void publish(AgendaFailure? failure, {required bool ready}) {
      _agendaState.value = (
        service: service,
        failure: failure,
        ready: ready,
        revision: _agendaState.value.revision + 1,
      );
    }

    publish(null, ready: false);
    try {
      await service.openAccount(_session.account.id);
      if (!_active) return;
      publish(null, ready: true);
      _bindings.onAgendaStoreOpened(service);
    } on Object catch (error, stack) {
      if (!_active) return;
      _session.diagnostics.capture(DiagnosticOperation.agenda, error, stack);
      final failure = error is AgendaException
          ? error.failure
          : AgendaFailure.unavailable;
      publish(failure, ready: false);
      _bindings.onAgendaStoreOpened(null, failure: failure);
    }
  }

  AgendaAccess get access => agendaAccess(
    liveState: _agendaLiveState,
    onChanged: _bindings.notifyAgendaChanged,
    prepareSync: (action, now) {
      final service = _agendaState.value.service;
      if (!_active || service == null)
        throw const AgendaException(AgendaFailure.inactive);
      return service.prepareSync(action, now);
    },
    ensureSchedule: _bindings.ensureAgendaSchedule,
    saver: _fileSaver(),
    systemCalendar: _systemCalendar?.call(),
    takePreloadedSnapshot: _takePreloadedSnapshot,
  );

  Future<void>? reopenIfFailed() {
    final state = _agendaState.value;
    if (_active && state.failure != null && state.service != null)
      return _open(state.service!);
    return null;
  }
}

AgendaAccess agendaAccess({
  required ValueListenable<AgendaLiveState> liveState,
  required VoidCallback onChanged,
  required AgendaSyncPrepare prepareSync,
  required Future<void> Function()? ensureSchedule,
  required AgendaFileSaver saver,
  SystemCalendarSyncAccess? systemCalendar,
  AgendaPreloadSnapshot? Function()? takePreloadedSnapshot,
}) => AgendaAccess(
  service: liveState.value.service,
  failure: liveState.value.failure,
  term: liveState.value.term,
  liveState: liveState,
  onChanged: onChanged,
  prepareSync: prepareSync,
  ensureSchedule: ensureSchedule,
  saveFile: (result, name, current) => saver.save(result.ics, name, current),
  systemCalendar: systemCalendar,
  takePreloadedSnapshot: takePreloadedSnapshot,
);
