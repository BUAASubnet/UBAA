import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

/// 首页按需成绩变化检查；只保存完整在线观察，不替代后端认证或写资格。
final class HostGradeScoreWatch {
  HostGradeScoreWatch({
    required AppSession session,
    required GradeScoreStore store,
    required VoidCallback onChanged,
    void Function(bool persisted)? onCheckComplete,
  }) : _session = session,
       _store = store,
       _onChanged = onChanged,
       _onCheckComplete = onCheckComplete;

  final AppSession _session;
  final GradeScoreStore _store;
  final VoidCallback _onChanged;
  final void Function(bool persisted)? _onCheckComplete;

  GradeScoreNotice? _notice;
  String? _noticeOwner;
  int _generation = 0;
  int? _checkedGeneration;
  Future<void>? _pending;
  bool _disposed = false;

  GradeScoreNotice? get notice => _notice;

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

  void syncScope() {
    if (_disposed || _noticeOwner == _localOwner) return;
    _noticeOwner = _localOwner;
    final hadNotice = _notice != null;
    _generation++;
    _checkedGeneration = null;
    _pending = null;
    _notice = null;
    if (hadNotice) _onChanged();
  }

  Future<void> check({bool forceRefresh = false}) {
    syncScope();
    final account = _currentAccount;
    final sessionGeneration = _session.accountGeneration;
    if (_disposed || account == null || _session.offline.value) {
      return Future<void>.value();
    }
    if (_pending case final pending?) return pending;
    if (!forceRefresh && _checkedGeneration == sessionGeneration) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _pending = completer.future;
    final generation = ++_generation;
    unawaited(
      _perform(
        account: account,
        generation: generation,
        sessionGeneration: sessionGeneration,
        forceRefresh: forceRefresh,
      ).whenComplete(completer.complete),
    );
    return completer.future;
  }

  bool _isCurrent(String account, int generation, int sessionGeneration) =>
      !_disposed &&
      _generation == generation &&
      _session.accountGeneration == sessionGeneration &&
      _localOwner != null &&
      _localOwner == _noticeOwner &&
      _currentAccount == account;

  Future<void> _perform({
    required String account,
    required int generation,
    required int sessionGeneration,
    required bool forceRefresh,
  }) async {
    var persisted = false;
    try {
      bool current() => _isCurrent(account, generation, sessionGeneration);
      final reads = await _loadTerms(
        forceRefresh: forceRefresh,
        isCurrent: current,
      );
      for (final read in reads) {
        if (!current()) return;
        final result = read.result;
        final route = read.resolvedRoute;
        if (result.evidence?.origin == DataOrigin.persisted ||
            result.evidence?.complete == false ||
            read.overview == null ||
            route == null) {
          continue;
        }
        final latest = GradeScoreBaseline.fromRead(read);
        if (latest.scores.isEmpty) continue;
        GradeScoreBaseline? legacy;
        if (!current()) return;
        try {
          legacy = await _store.update(account, route, latest);
        } on Object {}
        if (!current()) return;
        final previous = await _session.updateGradeScoreBaseline(
          latest: latest,
          legacy: legacy,
        );
        if (!current()) return;
        _checkedGeneration = sessionGeneration;
        persisted = true;
        final next = latest.compareWith(previous, route);
        if (next != null) {
          _notice = next;
          _onChanged();
        } else if (_notice != null &&
            (_notice!.route != route ||
                (reads.length == 1 && _notice!.termCode != read.code))) {
          _notice = null;
          _onChanged();
        }
      }
    } on Object {
      // 首页按需检查失败不阻断首页展示。
    } finally {
      if (_generation == generation) {
        _pending = null;
      }
      if (_isCurrent(account, generation, sessionGeneration)) {
        try {
          _onCheckComplete?.call(persisted);
        } on Object {}
      }
    }
  }

  Future<List<GradeTermRead>> _loadTerms({
    required bool forceRefresh,
    required bool Function() isCurrent,
  }) async {
    await _session.store.refreshCoreSlot(
      CoreSlotId.scheduleTerms,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    if (!isCurrent()) return const [];
    final termsResult = _session.store.scheduleTerms.value.data;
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
      return _session.accountScope.value.academic == StudentKind.graduate
          ? _loadGraduateTerms(forceRefresh)
          : const [];
    }
    final detail = selected.single;
    final code = (detail.presentation! as TermPresentation).code;
    final key = GradesTermKey(code);
    final store = _session.store;
    final slot = store.dynamicSlot<FeatureResult>(key);
    await store.refreshDynamicSlot<FeatureResult>(
      key,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    if (!isCurrent() || slot.value.issue != null || slot.value.data == null) {
      return const [];
    }
    return [
      GradeTermRead(code: code, name: detail.title, result: slot.value.data!),
    ];
  }

  Future<List<GradeTermRead>> _loadGraduateTerms(bool forceRefresh) async {
    const key = GradesOverviewKey();
    final store = _session.store;
    final slot = store.dynamicSlot<FeatureResult>(key);
    await store.refreshDynamicSlot<FeatureResult>(
      key,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final result = slot.value.data;
    final overview = result?.overview;
    if (slot.isDisposed ||
        slot.value.issue != null ||
        result?.error != null ||
        overview is! GraduateGradesOverview)
      return const [];
    final gradesByTerm = <String, List<GradePresentation>>{};
    for (final grade in overview.grades) {
      if (grade.termCode case final term? when term.isNotEmpty) {
        (gradesByTerm[term] ??= []).add(grade);
      }
    }
    return [
      for (final term in overview.terms)
        if (gradesByTerm[term.code] case final grades?)
          GradeTermRead(
            code: term.code,
            name: term.name,
            result: FeatureResult.success(
              resolvedRoute: result!.resolvedRoute,
              evidence: result.evidence,
              overview: GradesTermOverview(
                requestTerm: term.code,
                termCode: term.code,
                grades: grades,
                statistics: term.statistics,
              ),
            ),
          ),
    ];
  }

  void consumeNotice() {
    if (_disposed || _notice == null) return;
    _notice = null;
    _onChanged();
  }

  void dispose() {
    _disposed = true;
    _generation++;
    _pending = null;
  }
}
