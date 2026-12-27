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
  }) : _systemCalendar = systemCalendar {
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
    unawaited(_open(service));
  }

  final AuthenticatedSession _session;
  final HostSessionBindings _bindings;
  final AgendaFileSaver Function() _fileSaver;
  final SystemCalendarSyncAccess? Function()? _systemCalendar;
  bool get _active => !_disposed && _session.isActive;
  final ValueNotifier<
    ({AgendaService? service, AgendaFailure? failure, int revision})
  >
  _agendaState =
      ValueNotifier<
        ({AgendaService? service, AgendaFailure? failure, int revision})
      >((service: null, failure: null, revision: 0));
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
            term: _session.store.currentAgendaTerm,
            revision: agenda.revision + _bindings.agendaRevision.value,
          );
        },
      );

  ValueListenable<AgendaLiveState> get liveState => _agendaLiveState;
  int get agendaEpoch => _agendaState.value.revision;
  bool _disposed = false;

  void dispose() {
    _disposed = true;
    _agendaLiveState.dispose();
    _agendaState.dispose();
  }

  Future<void> _open(AgendaService service) async {
    void publish(AgendaFailure? failure) {
      _agendaState.value = (
        service: service,
        failure: failure,
        revision: _agendaState.value.revision + 1,
      );
    }

    publish(null);
    try {
      await service.openAccount(_session.account.id);
      if (!_active) return;
      publish(null);
      _bindings.onAgendaStoreOpened(service);
    } on Object catch (error, stack) {
      if (!_active) return;
      _session.diagnostics.capture(DiagnosticOperation.agenda, error, stack);
      final failure = error is AgendaException
          ? error.failure
          : AgendaFailure.unavailable;
      publish(failure);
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
);
