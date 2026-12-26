import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';

import '../store/resource_keys.dart';
import 'assignments/projection.dart';
import 'bridge_exceptions.dart';
import 'features/academic/projection.dart';
import 'features/spoc/judge_scan_projection.dart';
import 'features/spoc/projection.dart';
import 'support/mapping.dart';

Future<Object?> readLiveLocalDynamicSlot(
  BridgeClient client,
  DynamicResourceKey key, {
  String accountId = '',
}) async {
  switch (key) {
    case ExamArrangementKey():
      final r = await client.examArrangement(
        term: key.term,
        mode: BridgeReadMode.cached,
      );
      if (r == null) return null;
      final (data, meta) = r;
      return ReadResult<ExamArrangement>(
        data: data,
        resolvedRoute: meta.route,
        evidence: bridgePersistedEvidence(
          meta.fetchedAt ?? 0,
          meta.complete,
          accountId,
          scopeTerm: key.term,
        ),
      );
    case GradesTermKey():
      final r = await client.grades(
        term: key.term,
        mode: BridgeReadMode.cached,
      );
      if (r == null) return null;
      final (raw, meta) = r;
      final data = raw.termCode.trim().isNotEmpty
          ? raw
          : GradeData(
              termCode: key.term,
              grades: raw.grades,
              statistics: raw.statistics,
              undergraduateStatistics: raw.undergraduateStatistics,
            );
      return ReadResult<GradeData>(
        data: data,
        resolvedRoute: meta.route,
        evidence: bridgePersistedEvidence(
          meta.fetchedAt ?? 0,
          meta.complete,
          accountId,
        ),
        partialError: meta.complete
            ? null
            : const UiError(
                code: UbaaErrorCode.upstreamUnavailable,
                title: '读取不完整',
                message: '学校只返回了部分数据。',
                retryable: true,
              ),
      );
    case GradesOverviewKey():
      final r = await client.gradesOverview(mode: BridgeReadMode.cached);
      if (r == null) return null;
      final (data, meta) = r;
      if (data.graduate && data.statistics == null) {
        throw const BackendException(UbaaErrorCode.upstreamChanged);
      }
      return ReadResult<GradeOverview>(
        data: data,
        resolvedRoute: meta.route,
        evidence: bridgePersistedEvidence(
          meta.fetchedAt ?? 0,
          meta.complete,
          accountId,
        ),
      );
    case ScheduleWeekKey():
      final r = await client.scheduleWeek(
        term: key.term,
        week: key.week,
        mode: BridgeReadMode.cached,
      );
      if (r == null) return null;
      final (data, meta) = r;
      return bridgeWeekResult(
        data,
        bridgePersistedEvidence(meta.fetchedAt ?? 0, meta.complete, accountId),
        route: meta.route,
      );
    case ScheduleWeeksKey():
      final r = await client.scheduleWeeks(
        term: key.term,
        mode: BridgeReadMode.cached,
      );
      if (r == null) return null;
      final (data, meta) = r;
      return bridgeWithEvidence(
        bridgeWeeksResult(data, route: meta.route),
        bridgePersistedEvidence(meta.fetchedAt ?? 0, meta.complete, accountId),
      );
    case SpocDetailKey():
      final r = await client.spocAssignment(
        assignmentId: key.assignmentId,
        mode: BridgeReadMode.cached,
      );
      if (r == null) return null;
      final (data, meta) = r;
      return bridgeWithEvidence(
        bridgeMapSpocHomeDetail(data, meta.route),
        bridgePersistedEvidence(meta.fetchedAt ?? 0, meta.complete, accountId),
      );
    case JudgeSummariesKey():
      final r = await client.judgeAssignments(
        includeExpired: key.includeExpired,
        forceRefresh: false,
        mode: BridgeReadMode.cached,
      );
      if (r == null) return null;
      final (data, meta) = r;
      return projectCachedJudge(data, meta, accountId: accountId);
    case JudgeDetailKey():
      final r = await client.judgeAssignment(
        key: JudgeAssignmentKey(
          courseId: key.courseId,
          assignmentId: key.assignmentId,
        ),
        mode: BridgeReadMode.cached,
      );
      if (r == null) return null;
      final (data, meta) = r;
      return bridgeWithEvidence(
        bridgeJudgeDetailResult(data, meta.route),
        bridgePersistedEvidence(meta.fetchedAt ?? 0, meta.complete, accountId),
      );
    case CgyyKey():
      return _readCachedCgyy(client, key, accountId);
    case LibbookKey():
    case BykcKey():
    case ClassroomsKey():
    case YgdkRecordsKey():
    case LibraryLoansKey():
      return null;
  }
}

Future<Object?> _readCachedCgyy(
  BridgeClient client,
  CgyyKey key,
  String accountId,
) async {
  switch (key) {
    case CgyyOrdersKey():
      if (key.hangzhou) return null;
      final r = await client.cgyyOrders(
        campus: CampusArea.beijing,
        page: key.page,
        size: key.size,
        mode: BridgeReadMode.cached,
      );
      if (r == null) return null;
      final (data, meta) = r;
      return ReadResult<CgyyOrdersPage>(
        data: data,
        resolvedRoute: meta.route,
        pagination: PageInfo(
          page: data.number + 1,
          size: data.size <= 0 ? 1 : data.size,
          total: data.totalElements < 0 ? 0 : data.totalElements,
          totalPages: data.totalPages > 0 ? data.totalPages : null,
        ),
        evidence: bridgePersistedEvidence(
          meta.fetchedAt ?? 0,
          meta.complete,
          accountId,
        ),
      );
    case CgyyOrderDetailKey():
      final r = await client.cgyyOrderDetail(
        orderId: key.orderId,
        mode: BridgeReadMode.cached,
      );
      if (r == null) return null;
      final (data, meta) = r;
      return ReadResult<CgyyOrder>(
        data: data,
        resolvedRoute: meta.route,
        evidence: bridgePersistedEvidence(
          meta.fetchedAt ?? 0,
          meta.complete,
          accountId,
        ),
      );
    case CgyySitesKey():
    case CgyyDayKey():
      return null;
  }
}
