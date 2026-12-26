import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';

/// 首页按需成绩变化检查；只保存完整在线观察，不替代后端认证或写资格。
final class HostGradeScoreWatch {
  HostGradeScoreWatch({
    required AppSession session,
    GradeScoreStore? store,
    required VoidCallback onChanged,
    void Function(bool persisted)? onCheckComplete,
    bool Function()? autoCheckAllowed,
  }) : _session = session,
       _auth = session.current,
       _store = store,
       _onChanged = onChanged,
       _onCheckComplete = onCheckComplete,
       _autoCheckAllowed = autoCheckAllowed {
    _session.user.addListener(_checkConfirmedScope);
    _session.accountScope.addListener(_checkConfirmedScope);
  }

  final AppSession _session;
  final AuthenticatedSession _auth;
  final GradeScoreStore? _store;
  final VoidCallback _onChanged;
  final void Function(bool persisted)? _onCheckComplete;
  final bool Function()? _autoCheckAllowed;
  bool _homeReadyChecked = false;

  final _notices = <GradeScoreNotice>[];
  final _observed = <DynamicResourceKey, ReadMetadata>{};
  (String?, StudentKind?)? _scope;
  int _generation = 0;
  Future<void>? _pending;
  bool _disposed = false;

  GradeScoreNotice? get notice => _notices.firstOrNull;

  String? get _currentAccount {
    if (_session.phase.value != AppPhase.home) return null;
    final user = _session.user.value;
    final key = user?.schoolId?.trim().isNotEmpty == true
        ? user!.schoolId!
        : user?.username;
    return key?.trim().isNotEmpty == true ? key : null;
  }

  String? get _localOwner =>
      _session.phase.value == AppPhase.home ? _session.localAccountId : null;

  (String?, StudentKind?) get _scopeKey =>
      (_currentAccount, _session.accountScope.value.academic);

  void syncScope() {
    final scope = _scopeKey;
    if (_disposed || _scope == scope) return;
    _scope = scope;
    final hadNotice = _notices.isNotEmpty;
    _generation++;
    _pending = null;
    _observed.clear();
    _homeReadyChecked = false;
    _notices.clear();
    if (hadNotice) _onChanged();
  }

  void _checkConfirmedScope() {
    final previous = _scope;
    syncScope();
    if (previous != _scope) onForegroundResumed();
  }

  void onForegroundResumed([HomeState? home]) {
    _homeReadyChecked = false;
    if (home != null) {
      if (_autoCheckAllowed?.call() != false) onHomeReady(home);
      return;
    }
    if (_autoCheckAllowed?.call() == true) unawaited(check());
  }

  void onHomeReady(HomeState home) {
    syncScope();
    if (_homeReadyChecked ||
        !home.projected ||
        home.busy ||
        _session.offline.value ||
        _session.accountScope.value.academic == null) {
      return;
    }
    _homeReadyChecked = true;
    unawaited(check());
  }

  Future<void> check({bool forceRefresh = false}) {
    syncScope();
    final account = _currentAccount;
    final degree = _session.accountScope.value.academic;
    if (_disposed ||
        account == null ||
        _localOwner == null ||
        degree == null ||
        _session.offline.value) {
      return Future<void>.value();
    }
    if (_pending case final pending?) return pending;
    final completer = Completer<void>();
    _pending = completer.future;
    final generation = ++_generation;
    unawaited(
      _perform(
        account: account,
        generation: generation,
        degree: degree,
        forceRefresh: forceRefresh,
      ).whenComplete(completer.complete),
    );
    return completer.future;
  }

  bool _isCurrent(int generation) =>
      !_disposed &&
      _auth.isActive &&
      _generation == generation &&
      _scope == _scopeKey;

  Future<void> _perform({
    required String account,
    required int generation,
    required StudentKind degree,
    required bool forceRefresh,
  }) async {
    var persisted = false;
    try {
      bool current() => _isCurrent(generation);
      final reads = degree == StudentKind.graduate
          ? await _loadGraduateTerms(forceRefresh, current)
          : await _loadTerms(forceRefresh: forceRefresh, isCurrent: current);
      for (final read in reads) {
        if (!current()) return;
        final result = read.result;
        final route = read.resolvedRoute;
        if (result == null ||
            result.partialError != null ||
            result.evidence?.origin == DataOrigin.persisted ||
            result.evidence?.complete != true ||
            read.validData == null ||
            route == null) {
          continue;
        }
        final latest = GradeScoreBaseline.fromRead(read);
        if (latest.scores.isEmpty) continue;
        if (!current()) return;
        if (_store case final store?) {
          try {
            await _auth.trackWrite(store.update(account, route, latest));
          } on Exception catch (error) {
            debugPrint('grade score cache update failed: ${error.runtimeType}');
          }
        }
        if (!current()) return;
        GradeScoreBaseline? previous;
        try {
          previous = await _auth.updateGradeScoreBaseline(
            latest: latest,
            degree: degree,
          );
        } on Object catch (error, stack) {
          if (current()) {
            _session.diagnostics.capture(
              DiagnosticOperation.gradeWatch,
              error,
              stack,
              background: true,
            );
          }
          _observed.clear();
          continue;
        }
        if (!current()) return;
        persisted = true;
        final next = latest.compareWith(previous, route);
        if (next != null) {
          _notices.add(next);
          _onChanged();
        }
      }
    } on Object catch (error, stack) {
      if (_isCurrent(generation)) {
        _session.diagnostics.capture(
          DiagnosticOperation.gradeWatch,
          error,
          stack,
          background: true,
        );
      }
    } finally {
      if (_generation == generation) {
        _pending = null;
      }
      if (_isCurrent(generation)) {
        try {
          _onCheckComplete?.call(persisted);
        } on Exception catch (error) {
          debugPrint(
            'grade watch completion callback failed: ${error.runtimeType}',
          );
        }
      }
    }
  }

  Future<List<GradeTermRead>> _loadTerms({
    required bool forceRefresh,
    required bool Function() isCurrent,
  }) async {
    await _auth.store.refreshCoreSlot(
      CoreSlotId.scheduleTerms,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    if (!isCurrent()) return const [];
    final termsResult = _auth.store.scheduleTerms.value.data;
    final selected =
        (termsResult?.error == null
                ? termsResult?.details ?? const <FeatureDetail>[]
                : const <FeatureDetail>[])
            .where((detail) {
              final term = detail.presentation;
              return term is TermPresentation &&
                  term.selected &&
                  term.code.trim().isNotEmpty;
            })
            .toList(growable: false);
    if (selected.length != 1) {
      return const [];
    }
    final detail = selected.single;
    final code = (detail.presentation! as TermPresentation).code;
    final result = await _readGrades<GradeData>(
      GradesTermKey(code),
      forceRefresh,
      isCurrent,
    );
    return [
      if (result != null)
        GradeTermRead(code: code, name: detail.title, result: result),
    ];
  }

  Future<ReadResult<T>?> _readGrades<T>(
    DynamicResourceKey key,
    bool forceRefresh,
    bool Function() isCurrent,
  ) async {
    final store = _auth.store;
    final slot = store.dynamicSlot<ReadResult<T>>(key);
    if (!forceRefresh &&
        !slot.isStale(store.currentTimestamp()) &&
        identical(slot.value.data, _observed[key])) {
      return null;
    }
    await store.refreshDynamicSlot<ReadResult<T>>(
      key,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final result = slot.value.data;
    if (!isCurrent() ||
        slot.isDisposed ||
        slot.value.issue != null ||
        result == null ||
        result.partialError != null) {
      return null;
    }
    _observed[key] = result;
    return result;
  }

  Future<List<GradeTermRead>> _loadGraduateTerms(
    bool forceRefresh,
    bool Function() isCurrent,
  ) async {
    final result = await _readGrades<GradeOverview>(
      const GradesOverviewKey(),
      forceRefresh,
      isCurrent,
    );
    if (result == null ||
        !result.data.graduate ||
        result.data.statistics == null) {
      return const [];
    }
    final overview = result.data;
    final gradesByTerm = <String, List<Grade>>{};
    for (final grade in overview.grades) {
      if (grade.termCode case final term? when term.isNotEmpty) {
        (gradesByTerm[term] ??= []).add(grade);
      }
    }
    return [
      for (final term in overview.terms)
        if (gradesByTerm[term.termCode] case final grades?)
          GradeTermRead(
            code: term.termCode,
            name: term.termName,
            result: ReadResult<GradeData>(
              data: GradeData(
                termCode: term.termCode,
                grades: grades,
                statistics: term.statistics,
              ),
              resolvedRoute: result.resolvedRoute,
              evidence: result.evidence,
            ),
          ),
    ];
  }

  void consumeNotice() {
    if (_disposed || _notices.isEmpty) return;
    _notices.removeAt(0);
    _onChanged();
  }

  void dispose() {
    _disposed = true;
    _session.user.removeListener(_checkConfirmedScope);
    _session.accountScope.removeListener(_checkConfirmedScope);
    _generation++;
    _pending = null;
  }
}
