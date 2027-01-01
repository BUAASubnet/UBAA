import 'package:ubaa_bindings/ubaa_bindings.dart' hide SpocSubmitAction;
import 'package:ubaa_app/domain.dart';

import '../store/resource_keys.dart';
import 'bridge_exceptions.dart';
import 'support/mapping.dart';

Future<Object?> fetchLiveDynamicSlot(
  BridgeClient client,
  DynamicResourceKey key, {
  required String accountId,
  bool forceRefresh = false,
}) async {
  switch (key) {
    case LibbookKey():
      return _fetchLibbook(client, key, accountId);
    case CgyyKey():
      return _fetchCgyy(client, key, accountId);
    case BykcKey():
      return _fetchBykc(client, key, accountId);
    case LibraryLoansKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.libraryLoans(mode: BridgeReadMode.auto),
      );
      return bridgeReadResult<LibraryLoans>(
        data,
        meta,
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete && data.total == data.entries.length,
          savedForOffline: false,
        ),
      );
    case ClassroomsKey():
      return _fetchDynamicClassrooms(client, key);
    case ClassroomDetailKey():
      return _fetchDynamicClassroomDetail(client, key);
    case ScheduleWeekKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.scheduleWeek(
          term: key.term,
          week: key.week,
          mode: BridgeReadMode.auto,
        ),
      );
      return bridgeReadResult<WeeklySchedule>(
        data,
        meta,
        evidence: DataEvidence(
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete,
          savedForOffline: true,
          accountId: accountId,
        ),
      );
    case ScheduleWeeksKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.scheduleWeeks(term: key.term, mode: BridgeReadMode.auto),
      );
      return bridgeReadResult<List<Week>>(
        data,
        meta,
        evidence: DataEvidence(
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete,
          savedForOffline: true,
          accountId: accountId,
        ),
      );
    case ExamArrangementKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.examArrangement(term: key.term, mode: BridgeReadMode.auto),
      );
      return bridgeReadResult<ExamArrangement>(
        data,
        meta,
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete,
          savedForOffline: true,
          scopeTerm: key.term,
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
    case GradesTermKey():
      final (raw, meta) = bridgeRequireOnlineRead(
        await client.grades(term: key.term, mode: BridgeReadMode.auto),
      );
      final data = raw.termCode.trim().isNotEmpty
          ? raw
          : GradeData(
              termCode: key.term,
              grades: raw.grades,
              statistics: raw.statistics,
              undergraduateStatistics: raw.undergraduateStatistics,
            );
      return bridgeReadResult<GradeData>(
        data,
        meta,
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete,
          savedForOffline: false,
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
      final (data, meta) = bridgeRequireOnlineRead(
        await client.gradesOverview(mode: BridgeReadMode.auto),
      );
      if (data.graduate && data.statistics == null) {
        throw const BackendException(UbaaErrorCode.upstreamChanged);
      }
      return bridgeReadResult<GradeOverview>(
        data,
        meta,
        // Core 成功返回前核实全部成绩页，分页不完整会返回错误。
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: data.graduate && meta.complete,
          savedForOffline: false,
        ),
      );
    case SpocDetailKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.spocAssignment(
          assignmentId: key.assignmentId,
          mode: BridgeReadMode.auto,
        ),
      );
      return bridgeReadResult<SpocAssignmentDetail>(
        data,
        meta,
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete,
          savedForOffline: false,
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
      final (data, meta) = bridgeRequireOnlineRead(
        await client.judgeAssignments(
          includeExpired: key.includeExpired,
          forceRefresh: forceRefresh,
          mode: BridgeReadMode.auto,
        ),
      );
      final complete = meta.complete && meta.failedSubscopes.isEmpty;
      return bridgeReadResult<List<JudgeAssignmentSummary>>(
        data,
        meta,
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: complete,
          savedForOffline: true,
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
      final (data, meta) = bridgeRequireOnlineRead(
        await client.judgeAssignment(
          key: JudgeAssignmentKey(
            courseId: key.courseId,
            assignmentId: key.assignmentId,
          ),
          mode: BridgeReadMode.auto,
        ),
      );
      return bridgeReadResult<JudgeAssignmentDetail>(data, meta);
    case YgdkRecordsKey():
      final (data, meta) = await client.ygdkRecords(
        page: key.page,
        size: key.size,
        classifyId: key.classifyId,
      );
      return bridgeReadResult<YgdkRecordsPage>(
        data,
        meta,
        pagination: PageInfo(
          page: data.page <= 0 ? 1 : data.page,
          size: data.size <= 0 ? 1 : data.size,
          total: data.total < 0 ? 0 : data.total,
          hasMore: data.hasMore,
        ),
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete,
          savedForOffline: false,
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
    case SigninAttendanceCoursesKey():
      final (data, meta) = await client.signinAttendanceCourses(
        termCode: key.termCode,
      );
      return bridgeReadResult<SigninAttendanceCourses>(
        data,
        meta,
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete,
          savedForOffline: false,
          scopeTerm: data.selectedTermCode.isEmpty
              ? null
              : data.selectedTermCode,
        ),
      );
    case SigninCourseAttendanceKey():
      final courseId = bridgeRequiredQueryValue(key.courseId, '课程 ID');
      final (data, meta) = await client.signinCourseAttendance(
        courseId: courseId,
      );
      return bridgeReadResult<SigninCourseAttendance>(
        data,
        meta,
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete,
          savedForOffline: false,
        ),
      );
    case RepairListKey():
    case DormitoryKey():
    case HealthCloudKey():
    case IhomeConfigKey():
      throw UnsupportedError(
        '${key.runtimeType} is fetched through BridgeSessionClient services',
      );
  }
}

Future<Object> _fetchLibbook(
  BridgeClient client,
  LibbookKey key,
  String accountId,
) async {
  switch (key) {
    case LibbookLibrariesKey():
      final (data, meta) = await client.libbookLibraries(day: key.day);
      return bridgeReadResult<List<LibBookLibrary>>(data, meta);
    case LibbookAreasKey():
      final (data, meta) = await client.libbookAreas(
        premisesId: key.premisesId,
        storeyId: key.storeyId,
        day: key.day,
      );
      return bridgeReadResult<List<LibBookArea>>(data, meta);
    case LibbookAreaDetailKey():
      final (data, meta) = await client.libbookAreaSchedule(areaId: key.areaId);
      return bridgeReadResult<LibBookAreaSchedule>(data, meta);
    case LibbookSeatsKey():
      final areaId = bridgeRequiredQueryValue(key.areaId, '分区 ID');
      bridgeRequiredQueryValue(key.segment, '时段');
      final startTime = bridgeRequiredQueryValue(key.startTime, '开始时间');
      final endTime = bridgeRequiredQueryValue(key.endTime, '结束时间');
      final (data, meta) = await client.libbookSeats(
        areaId: areaId,
        day: key.day,
        startTime: startTime,
        endTime: endTime,
      );
      return bridgeReadResult<List<LibBookSeat>>(data, meta);
    case LibbookBookingsKey():
      final (data, meta) = await client.libbookBookings(
        page: key.page,
        limit: key.limit,
      );
      final complete = meta.complete && data.complete;
      return bridgeReadResult<LibBookBookingsPage>(
        data,
        meta,
        pagination: PageInfo(
          page: data.page <= 0 ? 1 : data.page,
          size: data.limit <= 0 ? 1 : data.limit,
          total: data.total < 0 ? 0 : data.total,
        ),
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: complete,
          savedForOffline: false,
        ),
        partialError: complete
            ? null
            : const UiError(
                code: UbaaErrorCode.upstreamUnavailable,
                title: '读取不完整',
                message: '学校只返回了部分数据。',
                retryable: true,
              ),
      );
  }
}

Future<Object> _fetchCgyy(
  BridgeClient client,
  CgyyKey key,
  String accountId,
) async {
  final campus = key.hangzhou ? CampusArea.hangzhou : CampusArea.beijing;
  switch (key) {
    case CgyySitesKey():
      final (data, meta) = await client.cgyySites(campus: campus);
      if (key.hangzhou) {
        return bridgeReadResult<List<CgyyVenueSite>>(data, meta);
      }
      return bridgeReadResult<List<CgyyVenueSite>>(
        data,
        meta,
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete,
          savedForOffline: false,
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
    case CgyyDayKey():
      final (data, meta) = await client.cgyyDayInfo(
        campus: campus,
        siteId: key.siteId,
        date: key.date,
      );
      return bridgeReadResult<CgyyDayInfo>(data, meta);
    case CgyyOrderDetailKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.cgyyOrderDetail(
          orderId: key.orderId,
          mode: BridgeReadMode.auto,
        ),
      );
      return bridgeReadResult<CgyyOrder>(data, meta);
    case CgyyOrdersKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.cgyyOrders(
          campus: campus,
          page: key.page,
          size: key.size,
          mode: BridgeReadMode.auto,
        ),
      );
      final pageInfo = PageInfo(
        page: data.number + 1,
        size: data.size <= 0 ? 1 : data.size,
        total: data.totalElements < 0 ? 0 : data.totalElements,
        totalPages: data.totalPages > 0 ? data.totalPages : null,
      );
      if (key.hangzhou) {
        return bridgeReadResult<CgyyOrdersPage>(
          data,
          meta,
          pagination: pageInfo,
        );
      }
      return bridgeReadResult<CgyyOrdersPage>(
        data,
        meta,
        pagination: pageInfo,
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete,
          savedForOffline: false,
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
  }
}

Future<Object> _fetchBykc(
  BridgeClient client,
  BykcKey key,
  String accountId,
) async {
  switch (key) {
    case BykcCoursesKey():
      final (data, meta) = await client.bykcCourseCatalog(
        page: key.page,
        size: key.size,
        all: key.all,
      );
      final complete = meta.complete && data.complete;
      return bridgeReadResult<BykcCourseCatalogPage>(
        data,
        meta,
        pagination: PageInfo(
          page: key.page,
          size: key.size <= 0 ? 1 : key.size,
          total: data.totalElements < 0 ? 0 : data.totalElements,
          totalPages: data.totalPages > 0 ? data.totalPages : null,
        ),
        evidence: DataEvidence(
          accountId: accountId,
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: complete,
          savedForOffline: false,
        ),
        partialError: complete
            ? null
            : const UiError(
                code: UbaaErrorCode.upstreamUnavailable,
                title: '读取不完整',
                message: '学校只返回了部分数据。',
                retryable: true,
              ),
      );
    case BykcCourseDetailKey():
      if (key.full) {
        final (data, meta) = await client.bykcCourseFullDetail(
          id: key.courseId,
        );
        return bridgeReadResult<BykcCourseFullDetail>(data, meta);
      }
      final (data, meta) = await client.bykcCourseDetail(id: key.courseId);
      return bridgeReadResult<BykcCourseFullDetail>(
        BykcCourseFullDetail(
          course: BykcCourseCatalogItem(
            course: data,
            audienceCampuses: const <String>[],
            hasSignPoints: false,
          ),
          audienceColleges: const <String>[],
          audienceTerms: const <String>[],
          audienceGroups: const <String>[],
        ),
        meta,
      );
    case BykcStatisticsKey():
      final (data, meta) = await client.bykcStatistics();
      return bridgeReadResult<BykcStatistics>(data, meta);
    case BykcProfileKey():
      final (data, meta) = await client.bykcProfile();
      return bridgeReadResult<BykcUserProfile>(data, meta);
    case BykcChosenDetailKey():
      return _fetchDynamicBykcChosenDetail(client, key, accountId);
  }
}

Future<ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>>
_fetchDynamicBykcChosenDetail(
  BridgeClient client,
  BykcChosenDetailKey key,
  String accountId,
) async {
  final (chosenData, chosenMeta) = bridgeRequireOnlineRead(
    await client.bykcChosenCourses(mode: BridgeReadMode.auto),
  );
  final matches = chosenData
      .where((item) => item.courseId == key.courseId)
      .toList(growable: false);
  // 退选后课程已不在已选列表中，跳过多余的课程详情请求。
  if (matches.length != 1) {
    return bridgeReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
      (null, null),
      chosenMeta,
      evidence: DataEvidence(
        accountId: accountId,
        origin: DataOrigin.online,
        fetchedAt: DateTime.now(),
        complete: chosenMeta.complete,
        savedForOffline: false,
      ),
    );
  }
  final (fullData, fullMeta) = await client.bykcCourseFullDetail(
    id: key.courseId,
  );
  return mergeBridgeReadMeta(
    bridgeReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
      (matches.single, fullData),
      chosenMeta,
      evidence: DataEvidence(
        accountId: accountId,
        origin: DataOrigin.online,
        fetchedAt: DateTime.now(),
        complete: chosenMeta.complete && fullMeta.complete,
        savedForOffline: false,
      ),
    ),
    fullMeta,
  );
}

/// 固定路线列表只用于查看，不能用来确认本次订单或证明无冲突。
Future<(CgyyOrdersPage, BridgeReadMeta)> readPinnedOrders(
  BridgeClient client,
  CgyyOrdersKey key,
  ConnectionMode route,
) async => bridgeRequireOnlineRead(
  await client.cgyyOrders(
    campus: key.hangzhou ? CampusArea.hangzhou : CampusArea.beijing,
    page: key.page,
    size: key.size,
    mode: route == ConnectionMode.direct
        ? BridgeReadMode.direct
        : BridgeReadMode.webVpn,
  ),
);

Future<ReadResult<BridgeClassroomQuery>> _fetchDynamicClassrooms(
  BridgeClient client,
  ClassroomsKey key,
) async {
  final (data, meta) = await client.classroomSearch(
    campus: key.campus,
    date: key.date,
  );
  return bridgeReadResult<BridgeClassroomQuery>(data, meta);
}

Future<ReadResult<ClassroomDetail>> _fetchDynamicClassroomDetail(
  BridgeClient client,
  ClassroomDetailKey key,
) async {
  final (data, meta) = await client.classroomDetail(
    campus: key.campus,
    floorId: key.floorId,
    roomId: key.roomId,
    date: key.date,
  );
  return bridgeReadResult<ClassroomDetail>(data, meta);
}
