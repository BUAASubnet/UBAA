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

  void syncScope() {
    if (_disposed) return;
    if (_session.phase.value == AppPhase.home) return;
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
      _currentAccount == account;

  Future<void> _perform({
    required String account,
    required int generation,
    required int sessionGeneration,
    required bool forceRefresh,
  }) async {
    var persisted = false;
    try {
      final read = await _loadCurrentTerm(forceRefresh: forceRefresh);
      if (!_isCurrent(account, generation, sessionGeneration) || read == null) {
        return;
      }
      if (read.result.evidence?.origin == DataOrigin.persisted ||
          read.result.evidence?.complete == false) {
        return;
      }
      if (read.result.error != null || read.overview == null) return;
      final route = read.resolvedRoute;
      if (route == null) return;
      final latest = GradeScoreBaseline.fromRead(read);
      if (latest.scores.isEmpty) return;
      if (_notice != null &&
          (_notice!.route != route || _notice!.termCode != read.code)) {
        _notice = null;
        _onChanged();
      }
      GradeScoreBaseline? legacy;
      try {
        legacy = await _store.update(account, route, latest);
      } on Object {}
      final previous = await _session.updateGradeScoreBaseline(
        latest: latest,
        legacy: legacy,
      );
      if (!_isCurrent(account, generation, sessionGeneration)) return;
      _checkedGeneration = sessionGeneration;
      persisted = true;
      final nextNotice = latest.compareWith(previous, route);
      if (nextNotice != null) {
        _notice = nextNotice;
        _onChanged();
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

  Future<GradeTermRead?> _loadCurrentTerm({required bool forceRefresh}) async {
    await _session.store.refreshCoreSlot(
      CoreSlotId.scheduleTerms,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final termsResult = _session.store.scheduleTerms.value.data;
    if (termsResult == null || termsResult.error != null) return null;
    final selected = termsResult.details
        .where((detail) {
          final term = detail.presentation;
          return term is TermPresentation &&
              term.selected &&
              term.code.trim().isNotEmpty;
        })
        .toList(growable: false);
    if (selected.length != 1) return null;
    final detail = selected.single;
    final code = (detail.presentation! as TermPresentation).code;
    final key = GradesTermKey(code);
    await _session.store.refreshDynamicSlot<FeatureResult>(
      key,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = _session.store.dynamicSlot<FeatureResult>(key).value;
    if (slot.issue != null || slot.data == null) return null;
    return GradeTermRead(code: code, name: detail.title, result: slot.data!);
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
