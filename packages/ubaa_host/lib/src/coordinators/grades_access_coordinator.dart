import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../callback_cache.dart';
import 'grade_score_watch.dart';

/// 读取并聚合本研成绩，提供多学期并行加载与进度反馈。
final class HostGradesAccess {
  HostGradesAccess(
    this._session,
    this._cache, {
    HostGradeScoreWatch? Function()? gradeWatch,
  }) : _gradeWatch = gradeWatch ?? (() => null);

  final AppSession _session;
  final HostCallbackCache _cache;
  final HostGradeScoreWatch? Function() _gradeWatch;

  Future<GradesAggregate> _loadGraduateGrades(bool forceRefresh) async {
    const key = GradesOverviewKey();
    await _session.store.refreshDynamicSlot<FeatureResult>(
      key,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = _session.store.dynamicSlot<FeatureResult>(key).value;
    final res = slot.data;
    if (res?.overview case final GraduateGradesOverview overview) {
      return projectGraduateAggregate(
        overview,
        res?.resolvedRoute,
        evidence: res?.evidence,
      );
    }
    if (slot.issue != null) throw slot.issue!;
    return _loadFallbackGrades(forceRefresh: forceRefresh);
  }

  Future<GradesAggregate> _loadAllGrades({
    bool forceRefresh = false,
    void Function(GradesAggregate)? onProgress,
  }) async {
    if (_session.accountScope.value.academic == StudentKind.graduate) {
      final grad = await _loadGraduateGrades(forceRefresh);
      onProgress?.call(grad);
      return grad;
    }
    await _session.store.refreshCoreSlot(
      CoreSlotId.scheduleTerms,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final termsSlot = _session.store.scheduleTerms.value;
    final termsResult = termsSlot.data;
    final termEntries = <(String code, String name)>[
      if (termsResult != null && termsResult.error == null)
        for (final detail in termsResult.details)
          if (detail.presentation case TermPresentation(
            :final code,
          ) when code.trim().isNotEmpty)
            (code.trim(), detail.title),
    ];
    if (termEntries.isEmpty) {
      return _loadFallbackGrades(forceRefresh: forceRefresh);
    }
    final currentTermCode = gradeCurrentTermCode(termsResult!.details);
    final reads = List<GradeTermRead?>.filled(termEntries.length, null);
    for (var i = 0; i < termEntries.length; i++) {
      final cached = _session.store
          .dynamicSlot<FeatureResult>(GradesTermKey(termEntries[i].$1))
          .value
          .data;
      if (cached != null) {
        reads[i] = GradeTermRead(
          code: termEntries[i].$1,
          name: termEntries[i].$2,
          result: cached,
        );
      }
    }
    GradesAggregate buildAggregate({UiError? error}) => GradesAggregate(
      currentTermCode: currentTermCode,
      termsEvidence: termsResult.evidence,
      error: error,
      terms: [
        for (var i = 0; i < termEntries.length; i++)
          reads[i] ??
              GradeTermRead(
                code: termEntries[i].$1,
                name: termEntries[i].$2,
                result: const FeatureResult.empty(),
              ),
      ],
    );
    if (!forceRefresh && reads.every((r) => r != null)) {
      final ready = buildAggregate();
      onProgress?.call(ready);
      return ready;
    }
    if (reads.any((r) => r != null)) onProgress?.call(buildAggregate());
    UiError? firstError;
    await Future.wait([
      for (var i = 0; i < termEntries.length; i++)
        () async {
          final key = GradesTermKey(termEntries[i].$1);
          await _session.store.refreshDynamicSlot<FeatureResult>(
            key,
            userInitiated: true,
            forceRefresh: forceRefresh,
          );
          final slot = _session.store.dynamicSlot<FeatureResult>(key).value;
          firstError ??= slot.issue ?? slot.data?.error;
          final res =
              slot.data ??
              (slot.issue != null
                  ? FeatureResult.failure(slot.issue!)
                  : const FeatureResult.empty());
          reads[i] = GradeTermRead(
            code: termEntries[i].$1,
            name: termEntries[i].$2,
            result: res,
          );
          onProgress?.call(buildAggregate());
        }(),
    ]);
    return buildAggregate(error: firstError);
  }

  Future<GradesAggregate> _loadFallbackGrades({
    required bool forceRefresh,
  }) async {
    await _session.store.refreshCoreSlot(
      CoreSlotId.grades,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = _session.store.grades.value;
    if (slot.issue != null) throw slot.issue!;
    final res = slot.data;
    if (res?.overview is GraduateGradesOverview) {
      return projectGraduateAggregate(
        res!.overview! as GraduateGradesOverview,
        res.resolvedRoute,
        evidence: res.evidence,
      );
    }
    return GradesAggregate(
      currentTermCode: null,
      termsEvidence: res?.evidence,
      terms: [
        if (res != null) GradeTermRead(code: '', name: '当前学期', result: res),
      ],
    );
  }

  GradesDetailAccess get access {
    final watch = _gradeWatch();
    return _cache.resolveGradesAccess(
      loadAllGrades: _loadAllGrades,
      scoreNotice: watch?.notice,
      consumeNotice: watch?.consumeNotice,
    );
  }
}
