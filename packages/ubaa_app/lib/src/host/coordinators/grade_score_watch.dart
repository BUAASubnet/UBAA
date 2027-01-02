import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';

/// 首页按需成绩变化检查；只保存完整在线观察，不替代后端认证或写资格。
final class HostGradeScoreWatch {
  HostGradeScoreWatch({
    required AppSession session,
    required VoidCallback onChanged,
    void Function(bool persisted)? onCheckComplete,
    bool Function()? autoCheckAllowed,
  }) : _session = session,
       _auth = session.current,
       _onChanged = onChanged,
       _onCheckComplete = onCheckComplete,
       _autoCheckAllowed = autoCheckAllowed {
    _scope = _scopeKey;
    _session.user.addListener(_checkConfirmedScope);
    _session.accountScope.addListener(_checkConfirmedScope);
    unawaited(consumeBackgroundEvents());
  }

  final AppSession _session;
  final AuthenticatedSession _auth;
  final VoidCallback _onChanged;
  final void Function(bool persisted)? _onCheckComplete;
  final bool Function()? _autoCheckAllowed;
  bool _homeReadyChecked = false;

  final _notices = <GradeScoreNotice>[];
  final _observed = <DynamicResourceKey, ReadMetadata>{};
  (String?, StudentKind?)? _scope;
  int _generation = 0;
  Future<void>? _pending;
  Future<void>? _bgConsumePending;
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
    final previous = _scope;
    _scope = scope;
    final accountChanged =
        previous != null && previous.$1 != null && previous.$1 != scope.$1;
    final hadNotice = _notices.isNotEmpty;
    _generation++;
    _pending = null;
    _observed.clear();
    _homeReadyChecked = false;
    if (accountChanged) {
      _notices.clear();
      if (hadNotice) _onChanged();
    }
  }

  void _checkConfirmedScope() {
    final previous = _scope;
    syncScope();
    if (previous != _scope) onForegroundResumed();
  }

  void onForegroundResumed([HomeState? home]) {
    _homeReadyChecked = false;
    unawaited(consumeBackgroundEvents());
    if (home != null) {
      if (_autoCheckAllowed?.call() != false) onHomeReady(home);
      return;
    }
    if (_autoCheckAllowed?.call() == true) unawaited(check());
  }

  /// 消费后台通知库中尚未并入前台 `user.sqlite::grade_baselines` 的成绩事件并呈现未读红点。
  Future<void> consumeBackgroundEvents() {
    if (_disposed || !_auth.isActive || _auth.accounts.ephemeral) {
      return Future<void>.value();
    }
    if (_bgConsumePending case final pending?) return pending;
    final completer = Completer<void>();
    _bgConsumePending = completer.future;
    unawaited(
      _performConsumeBackgroundEvents().whenComplete(() {
        if (identical(_bgConsumePending, completer.future)) {
          _bgConsumePending = null;
        }
        completer.complete();
      }),
    );
    return completer.future;
  }

  Future<void> _performConsumeBackgroundEvents() async {
    Uint8List? key;
    try {
      key = await _auth.accounts.secrets.readExistingNotificationKeyBytes();
      if (key == null || _disposed || !_auth.isActive) return;
      final notices = await _auth.trackWrite(
        _auth.client.consumeBackgroundGradeEvents(
          configDir: _session.configDir,
          accountId: _auth.account.id,
          notificationsDbKey: key,
        ),
      );
      if (_disposed || !_auth.isActive || notices.isEmpty) return;
      var added = false;
      for (final notice in notices) {
        if (!_notices.any((existing) => _sameNotice(existing, notice))) {
          _notices.add(notice);
          added = true;
        }
      }
      if (added) {
        _onChanged();
      }
      _auth.markBackgroundGrantDirty();
    } on Object catch (error, stack) {
      if (!_disposed && _auth.isActive) {
        _session.diagnostics.capture(
          DiagnosticOperation.gradeWatch,
          error,
          stack,
          background: true,
        );
      }
    } finally {
      key?.fillRange(0, key.length, 0);
    }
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
    required int generation,
    required StudentKind degree,
    required bool forceRefresh,
  }) async {
    var persisted = false;
    try {
      bool current() => _isCurrent(generation);
      await consumeBackgroundEvents();
      if (!current()) return;
      final comparisons = <GradeComparison>[];
      if (degree == StudentKind.graduate) {
        final result = await _readGrades<GradeOverview>(
          const GradesOverviewKey(),
          forceRefresh,
          current,
        );
        if (!current() ||
            result == null ||
            !result.data.graduate ||
            result.data.statistics == null ||
            result.evidence?.complete != true ||
            result.evidence?.origin == DataOrigin.persisted ||
            result.resolvedRoute == null)
          return;
        comparisons.addAll(
          await _auth.trackWrite(
            _auth.client.compareAndUpdateGraduateGradeBaselines(
              route: result.resolvedRoute!,
              data: result.data,
            ),
          ),
        );
      } else {
        final reads = await _loadTerms(
          forceRefresh: forceRefresh,
          isCurrent: current,
        );
        for (final read in reads) {
          final result = read.result;
          if (!current() ||
              result == null ||
              read.validData == null ||
              result.evidence?.complete != true ||
              result.evidence?.origin == DataOrigin.persisted ||
              read.resolvedRoute == null)
            continue;
          comparisons.add(
            await _auth.trackWrite(
              _auth.client.compareAndUpdateUndergraduateGradeBaseline(
                route: read.resolvedRoute!,
                termCode: read.code,
                termName: read.name,
                data: read.validData!,
              ),
            ),
          );
        }
      }
      if (!current()) return;
      persisted = comparisons.isNotEmpty;
      if (persisted) {
        _auth.markBackgroundGrantDirty();
      }
      for (final comparison in comparisons) {
        if (comparison.notice case final notice?) {
          _notices.add(notice);
          _onChanged();
        }
      }
    } on Object catch (error, stack) {
      if (_isCurrent(generation)) {
        _observed.clear();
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
        (termsResult?.partialError == null
                ? termsResult?.data ?? const <Term>[]
                : const <Term>[])
            .where((term) => term.selected && term.itemCode.trim().isNotEmpty)
            .toList(growable: false);
    if (selected.length != 1) {
      return const [];
    }
    final term = selected.single;
    final code = term.itemCode.trim();
    final result = await _readGrades<GradeData>(
      GradesTermKey(code),
      forceRefresh,
      isCurrent,
    );
    return [
      if (result != null)
        GradeTermRead(code: code, name: term.itemName, result: result),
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

  static bool _sameNotice(GradeScoreNotice a, GradeScoreNotice b) =>
      a.termCode == b.termCode &&
      a.termName == b.termName &&
      a.route == b.route &&
      listEquals(a.changes, b.changes);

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
