import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';

/// 读取并聚合本研成绩，提供多学期并行加载与进度反馈。
final class HostGradesAccess {
  HostGradesAccess(this._session);

  final AuthenticatedSession _session;

  Future<GradesAggregate> _loadGraduateGrades(bool forceRefresh) async {
    const key = GradesOverviewKey();
    await _session.store.refreshDynamicSlot<ReadResult<GradeOverview>>(
      key,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = _session.store
        .dynamicSlot<ReadResult<GradeOverview>>(key)
        .value;
    final res = slot.data;
    if (res != null && res.data.graduate && res.data.statistics != null) {
      return projectGraduateAggregate(
        res.data,
        res.resolvedRoute,
        evidence: res.evidence,
      );
    }
    if (slot.issue != null) throw slot.issue!;
    return _loadFallbackGrades(forceRefresh: forceRefresh);
  }

  Future<GradesAggregate> _loadAllGrades({
    bool forceRefresh = false,
    void Function(GradesAggregate)? onProgress,
  }) async {
    if (_session.store.accountScopeSnapshot.academic == StudentKind.graduate) {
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
    final termCode = res?.data.termCode.trim() ?? '';
    return GradesAggregate(
      currentTermCode: termCode.isNotEmpty ? termCode : null,
      termsEvidence: res?.evidence,
      undergraduateStatistics: res?.data.undergraduateStatistics,
      graduateStatistics: res?.data.statistics,
      terms: [
        if (res != null)
          GradeTermRead(code: termCode, name: '当前学期', result: res),
      ],
    );
  }

  Future<GradesAggregate> loadAllGrades(
    bool forceRefresh,
    void Function(GradesAggregate)? onProgress,
  ) => _loadAllGrades(forceRefresh: forceRefresh, onProgress: onProgress);
}
