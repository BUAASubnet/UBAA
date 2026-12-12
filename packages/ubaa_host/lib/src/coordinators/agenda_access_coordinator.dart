import 'dart:async';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart'
    show AgendaFileSaver, DiagnosticOperation;
import 'package:ubaa_ui/ubaa_ui.dart';

import '../callback_cache.dart';
import '../session_bindings.dart';

/// 管理当前账号的离线日程服务、打开状态和页面接线。
final class HostAgendaAccess {
  HostAgendaAccess(
    this._session,
    this._bindings,
    this._cache,
    this._fileSaver,
  ) {
    _session.user.addListener(_onSessionChanged);
    _session.phase.addListener(_onSessionChanged);
  }

  final AppSession _session;
  final HostSessionBindings _bindings;
  final HostCallbackCache _cache;
  final AgendaFileSaver Function() _fileSaver;

  ({
    AgendaBackend backend,
    String accountKey,
    int generation,
    AgendaService service,
  })?
  _agendaCache;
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
            term: _currentAgendaTerm(),
            revision: agenda.revision + _bindings.agendaRevision.value,
          );
        },
      );

  int get agendaEpoch => _agendaState.value.revision;
  bool _disposed = false;

  void dispose() {
    _disposed = true;
    _session.user.removeListener(_onSessionChanged);
    _session.phase.removeListener(_onSessionChanged);
    final cached = _agendaCache;
    _agendaCache = null;
    if (cached != null) unawaited(cached.service.dispose());
    _agendaLiveState.dispose();
    _agendaState.dispose();
  }

  void _onSessionChanged() {
    final cached = _agendaCache;
    if (cached != null && cached.generation != _session.accountGeneration) {
      _clearAgendaService();
    }
  }

  void _clearAgendaService() {
    final old = _agendaCache;
    _agendaCache = null;
    if (old == null) return;
    unawaited(old.service.dispose());
    Future.microtask(() {
      if (!_disposed && _agendaCache == null) {
        _agendaState.value = (
          service: null,
          failure: null,
          revision: _agendaState.value.revision + 1,
        );
        _bindings.onAgendaStoreOpened(null);
      }
    });
  }

  String _currentAgendaTerm() {
    final weeks = _session.store.scheduleWeeks.value.data?.details;
    if (weeks != null) {
      for (final detail in weeks) {
        final p = detail.presentation;
        if (p is WeekPresentation && p.responseTerm.trim().isNotEmpty) {
          return p.responseTerm.trim();
        }
        if (p is WeekPresentation && p.requestTerm.trim().isNotEmpty) {
          return p.requestTerm.trim();
        }
      }
    }
    final terms = _session.store.scheduleTerms.value.data?.details;
    if (terms != null) {
      for (final detail in terms) {
        final p = detail.presentation;
        if (p is TermPresentation && p.selected && p.code.trim().isNotEmpty) {
          return p.code.trim();
        }
      }
    }
    return '';
  }

  AgendaService? _resolveAgendaService(LocalDataOwnerScope owner) {
    final backend = _session.agendaBackend;
    final generation = _session.accountGeneration;
    final agendaAccountId = (_session.localAccountId?.isNotEmpty == true)
        ? _session.localAccountId!
        : owner.accountKey;
    if (_disposed || backend == null || agendaAccountId.isEmpty) {
      _clearAgendaService();
      return null;
    }
    final cached = _agendaCache;
    if (cached != null &&
        identical(cached.backend, backend) &&
        cached.accountKey == agendaAccountId &&
        cached.generation == generation) {
      return cached.service;
    }
    if (cached != null) unawaited(cached.service.dispose());
    final service = AgendaService(
      backend,
      syncDebounce: const Duration(seconds: 3),
    );
    service.onFailure = (error, stack) {
      if (_disposed ||
          generation != _session.accountGeneration ||
          !identical(service, _agendaCache?.service)) {
        return;
      }
      if (error is AgendaException &&
          (error.failure == AgendaFailure.inactive ||
              error.failure == AgendaFailure.superseded)) {
        return;
      }
      _session.diagnostics.capture(
        DiagnosticOperation.agenda,
        error,
        stack,
        background: true,
      );
    };
    service.onRecoverAuth = (_, _, _) => _session.recoverAuthForAgendaSync();
    _agendaCache = (
      backend: backend,
      accountKey: agendaAccountId,
      generation: generation,
      service: service,
    );
    unawaited(_openAgendaService(service, agendaAccountId, generation));
    return service;
  }

  Future<void> _openAgendaService(
    AgendaService service,
    String accountId,
    int generation,
  ) async {
    Future.microtask(() {
      if (!_disposed &&
          _agendaCache?.service == service &&
          _session.accountGeneration == generation) {
        _agendaState.value = (
          service: service,
          failure: null,
          revision: _agendaState.value.revision + 1,
        );
      }
    });
    try {
      await service.openAccount(accountId);
      if (!_disposed &&
          _agendaCache?.service == service &&
          _session.accountGeneration == generation) {
        _agendaState.value = (
          service: service,
          failure: null,
          revision: _agendaState.value.revision + 1,
        );
        _bindings.onAgendaStoreOpened(service);
      }
    } on Object catch (error, stack) {
      if (!_disposed &&
          _agendaCache?.service == service &&
          _session.accountGeneration == generation) {
        _session.diagnostics.capture(DiagnosticOperation.agenda, error, stack);
        _agendaState.value = (
          service: service,
          failure: error is AgendaException
              ? error.failure
              : AgendaFailure.unavailable,
          revision: _agendaState.value.revision + 1,
        );
        _bindings.onAgendaStoreOpened(null);
      }
    }
  }

  AgendaAccess access(LocalDataOwnerScope owner) {
    _resolveAgendaService(owner);
    return _cache.resolveAgendaAccess(
      liveState: _agendaLiveState,
      onChanged: _bindings.notifyAgendaChanged,
      prepareSync: (action, now) {
        final current = _agendaCache;
        if (current == null ||
            current.generation != _session.accountGeneration) {
          throw const AgendaException(AgendaFailure.inactive);
        }
        return current.service.prepareSync(action, now);
      },
      ensureSchedule: _bindings.ensureAgendaSchedule,
      saver: _fileSaver(),
    );
  }

  Future<void>? reopenIfFailed() {
    final agenda = _agendaCache;
    if (agenda != null &&
        agenda.generation == _session.accountGeneration &&
        _agendaState.value.service == agenda.service &&
        _agendaState.value.failure != null) {
      return _openAgendaService(
        agenda.service,
        agenda.accountKey,
        agenda.generation,
      );
    }
    return null;
  }
}
