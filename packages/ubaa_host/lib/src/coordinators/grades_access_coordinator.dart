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
    final grades = await loadUndergraduateGradeTerms(
      _session.store,
      _session.store.scheduleTerms.value.data,
      forceRefresh: forceRefresh,
      onProgress: onProgress,
    );
    if (grades == null) return _loadFallbackGrades(forceRefresh: forceRefresh);
    return grades;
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
