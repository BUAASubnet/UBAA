import 'package:ubaa_bindings/ubaa_bindings.dart' hide SpocSubmitAction;
import 'package:ubaa_app/domain.dart';

import '../store/resource_keys.dart';
import 'bridge_exceptions.dart';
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
      return ReadResult<WeeklySchedule>(
        data: data,
        resolvedRoute: meta.route,
        evidence: bridgePersistedEvidence(
          meta.fetchedAt ?? 0,
          meta.complete,
          accountId,
        ),
      );
    case ScheduleWeeksKey():
      final r = await client.scheduleWeeks(
        term: key.term,
        mode: BridgeReadMode.cached,
      );
      if (r == null) return null;
      final (data, meta) = r;
      return ReadResult<List<Week>>(
        data: data,
        resolvedRoute: meta.route,
        evidence: bridgePersistedEvidence(
          meta.fetchedAt ?? 0,
          meta.complete,
          accountId,
        ),
      );
    case SpocDetailKey():
      final r = await client.spocAssignment(
        assignmentId: key.assignmentId,
        mode: BridgeReadMode.cached,
      );
      if (r == null) return null;
      final (data, meta) = r;
      return ReadResult<SpocAssignmentDetail>(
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
    case JudgeSummariesKey():
      final r = await client.judgeAssignments(
        includeExpired: key.includeExpired,
        forceRefresh: false,
        mode: BridgeReadMode.cached,
      );
      if (r == null) return null;
      final (data, meta) = r;
      final complete = meta.complete && meta.failedSubscopes.isEmpty;
      return ReadResult<List<JudgeAssignmentSummary>>(
        data: data,
        resolvedRoute: meta.route,
        evidence: bridgePersistedEvidence(
          meta.fetchedAt ?? 0,
          complete,
          accountId,
        ),
        partialError: complete
            ? null
            : UiError(
                code: UbaaErrorCode.upstreamUnavailable,
                title: '希冀作业扫描未完成',
                message: meta.failedSubscopes.isEmpty
                    ? '请刷新后重试'
                    : '有 ${meta.failedSubscopes.length} 个希冀课程未能加载',
              ),
      );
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
      return ReadResult<JudgeAssignmentDetail>(
        data: data,
        resolvedRoute: meta.route,
        evidence: bridgePersistedEvidence(
          meta.fetchedAt ?? 0,
          meta.complete,
          accountId,
        ),
      );
    case CgyyKey():
      return _readCachedCgyy(client, key, accountId);
    case LibraryLoansKey():
      final row = await client.libraryLoans(mode: BridgeReadMode.cached);
      if (row == null) return null;
      final (data, meta) = row;
      return ReadResult<LibraryLoans>(
        data: data,
        resolvedRoute: meta.route,
        evidence: bridgePersistedEvidence(
          meta.fetchedAt ?? 0,
          meta.complete && data.entries.length == data.total,
          accountId,
        ),
      );
    case LibbookBookingsKey():
      final row = await client.libbookBookings(
        page: key.page,
        limit: key.limit,
        mode: BridgeReadMode.cached,
      );
      if (row == null) return null;
      final (data, meta) = row;
      return ReadResult<LibBookBookingsPage>(
        data: data,
        resolvedRoute: meta.route,
        pagination: PageInfo(
          page: data.page <= 0 ? 1 : data.page,
          size: data.limit <= 0 ? 1 : data.limit,
          total: data.total < 0 ? 0 : data.total,
        ),
        evidence: bridgePersistedEvidence(
          meta.fetchedAt ?? 0,
          meta.complete && data.complete,
          accountId,
        ),
      );
    case LibbookKey():
    case BykcKey():
    case ClassroomsKey():
    case ClassroomDetailKey():
    case YgdkRecordsKey():
    case SigninAttendanceCoursesKey():
    case SigninCourseAttendanceKey():
    case RepairListKey():
    case DormitoryKey():
    case HealthCloudKey():
    case IhomeConfigKey():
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
      final r = await client.cgyyOrders(
        campus: key.hangzhou ? CampusArea.hangzhou : CampusArea.beijing,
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
