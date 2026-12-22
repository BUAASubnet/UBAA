import 'dart:collection';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';

import '../store/resource_keys.dart';
import 'assignments/projection.dart';
import 'features/academic/graduate_projection.dart';
import 'features/academic/projection.dart';
import 'features/bykc/projection.dart';
import 'features/cgyy/projection.dart';
import 'features/libbook/projection.dart';
import 'features/spoc/judge_scan_projection.dart';
import 'features/spoc/projection.dart';
import 'features/ygdk/projection.dart';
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
      final read = bridgeRequireOnlineRead(
        await client.libraryLoans(mode: BridgeReadMode.auto),
      );
      return OnlineLibraryLoans(read, accountId);
    case ClassroomsKey():
      return _fetchDynamicClassrooms(client, key);
    case ScheduleWeekKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.scheduleWeek(
          term: key.term,
          week: key.week,
          mode: BridgeReadMode.auto,
        ),
      );
      return bridgeWeekResult(
        data,
        DataEvidence(
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: meta.complete,
          savedForOffline: true,
          accountId: accountId,
        ),
        route: meta.route,
      );
    case ScheduleWeeksKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.scheduleWeeks(term: key.term, mode: BridgeReadMode.auto),
      );
      return bridgeWeeksResult(data, route: meta.route);
    case ExamArrangementKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.examArrangement(term: key.term, mode: BridgeReadMode.auto),
      );
      return bridgeExamsResult(data, key.term, meta.route);
    case GradesTermKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.grades(term: key.term, mode: BridgeReadMode.auto),
      );
      return bridgeOnlineRead(
        bridgeGradesResult(data, key.term, meta.route),
        complete: meta.complete,
        accountId: accountId,
      );
    case GradesOverviewKey():
      return bridgeReadGraduateGrades(client, accountId);
    case SpocDetailKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.spocAssignment(
          assignmentId: key.assignmentId,
          mode: BridgeReadMode.auto,
        ),
      );
      return bridgeOnlineRead(
        bridgeMapSpocHomeDetail(data, meta.route),
        complete: meta.complete,
        accountId: accountId,
      );
    case JudgeSummariesKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.judgeAssignments(
          includeExpired: key.includeExpired,
          forceRefresh: forceRefresh,
          mode: BridgeReadMode.auto,
        ),
      );
      return projectJudgeScan(data, meta, includeExpired: key.includeExpired);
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
      return bridgeJudgeDetailResult(data, meta.route);
    case YgdkRecordsKey():
      final (data, meta) = await client.ygdkRecords(
        page: key.page,
        size: key.size,
        classifyId: key.classifyId,
      );
      return bridgeMapYgdkRecordsResult(data, meta.route);
  }
}

Future<FeatureResult> _fetchLibbook(
  BridgeClient client,
  LibbookKey key,
  String accountId,
) async {
  switch (key) {
    case LibbookLibrariesKey():
      final (data, meta) = await client.libbookLibraries(day: key.day);
      return bridgeProjectLibbookLibraries(data, meta.route, key);
    case LibbookAreasKey():
      final (data, meta) = await client.libbookAreas(
        premisesId: key.premisesId,
        storeyId: key.storeyId,
        day: key.day,
      );
      return bridgeProjectLibbookAreas(data, meta.route, key);
    case LibbookAreaDetailKey():
      final (data, meta) = await client.libbookAreaSchedule(areaId: key.areaId);
      return bridgeProjectLibbookSchedule(data, meta.route);
    case LibbookSeatsKey():
      final (data, meta) = await client.libbookSeats(
        areaId: key.areaId,
        day: key.day,
        startTime: key.startTime,
        endTime: key.endTime,
      );
      return bridgeProjectLibbookSeats(data, meta.route, key);
    case LibbookBookingsKey():
      final (data, meta) = await client.libbookBookings(
        page: key.page,
        limit: key.limit,
      );
      return bridgeOnlineRead(
        bridgeProjectLibbookBookings(data, meta.route),
        complete: meta.complete,
        accountId: accountId,
      );
  }
}

Future<FeatureResult> _fetchCgyy(
  BridgeClient client,
  CgyyKey key,
  String accountId,
) async {
  final campus = key.hangzhou ? CampusArea.hangzhou : CampusArea.beijing;
  switch (key) {
    case CgyySitesKey():
      final today = homeDateKey(homeCampusTime(DateTime.now()));
      final (data, meta) = await client.cgyySites(campus: campus);
      final sites = bridgeProjectCgyySites(data, meta.route, today, key);
      return key.hangzhou
          ? sites
          : bridgeOnlineRead(
              sites,
              complete: meta.complete,
              accountId: accountId,
            );
    case CgyyDayKey():
      final (data, meta) = await client.cgyyDayInfo(
        campus: campus,
        siteId: key.siteId,
        date: key.date,
      );
      return bridgeMapCgyyDayInfo(data, meta.route);
    case CgyyOrderDetailKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.cgyyOrderDetail(
          orderId: key.orderId,
          mode: BridgeReadMode.auto,
        ),
      );
      return bridgeMapCgyyOrderDetailResult(data, meta.route);
    case CgyyOrdersKey():
      final (data, meta) = bridgeRequireOnlineRead(
        await client.cgyyOrders(
          campus: campus,
          page: key.page,
          size: key.size,
          mode: BridgeReadMode.auto,
        ),
      );
      if (key.hangzhou) {
        return bridgeMapHangzhouCgyyOrdersResult(data, meta.route);
      }
      return bridgeOnlineRead(
        bridgeMapCgyyOrdersResult(data, meta.route),
        complete: meta.complete,
        accountId: accountId,
      );
  }
}

Future<FeatureResult> _fetchBykc(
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
      return bridgeOnlineRead(
        bridgeProjectBykcCatalog(data, meta.route, key),
        complete: meta.complete && data.complete,
        accountId: accountId,
      );
    case BykcCourseDetailKey():
      if (key.full) {
        final (data, meta) = await client.bykcCourseFullDetail(
          id: key.courseId,
        );
        return bridgeProjectBykcFullDetail(data, meta.route);
      }
      final (data, meta) = await client.bykcCourseDetail(id: key.courseId);
      return bridgeProjectBykcDetail(data, meta.route);
    case BykcStatisticsKey():
      final (data, meta) = await client.bykcStatistics();
      return bridgeProjectBykcStatistics(data, meta.route);
    case BykcProfileKey():
      final (data, meta) = await client.bykcProfile();
      return bridgeProjectBykcProfile(data, meta.route);
    case BykcChosenDetailKey():
      return _fetchDynamicBykcChosenDetail(client, key);
  }
}

Future<FeatureResult> _fetchDynamicBykcChosenDetail(
  BridgeClient client,
  BykcChosenDetailKey key,
) async {
  final (chosenData, chosenMeta) = bridgeRequireOnlineRead(
    await client.bykcChosenCourses(mode: BridgeReadMode.auto),
  );
  // 退选后课程已不在已选列表中，跳过多余的课程详情请求。
  if (chosenData.every((item) => item.courseId != key.courseId)) {
    return bridgeProjectBykcChosen(chosenData, chosenMeta.route);
  }
  final (fullData, _) = await client.bykcCourseFullDetail(id: key.courseId);
  final fullPresentation = bridgeBykcCoursePresentation(
    fullData.course.course,
    isDetail: true,
    catalog: fullData.course,
    supplement: bridgeBykcSupplement(fullData),
  );
  return bridgeProjectBykcChosen(
    chosenData,
    chosenMeta.route,
    fullDetail: fullPresentation,
  );
}

/// 空列表也保留本次读取的总数、原路线和证据；现有页面继续按列表展示。
final class OnlineLibraryLoans extends UnmodifiableListView<LibraryLoan> {
  OnlineLibraryLoans((LibraryLoans, BridgeReadMeta) source, String accountId)
    : route = source.$2.route,
      evidence = DataEvidence(
        accountId: accountId,
        origin: DataOrigin.online,
        fetchedAt: DateTime.now(),
        complete:
            source.$2.complete && source.$1.total == source.$1.entries.length,
        savedForOffline: false,
      ),
      super(source.$1.entries);
  final ConnectionMode route;
  final DataEvidence evidence;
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

Future<FeatureResult> _fetchDynamicClassrooms(
  BridgeClient client,
  ClassroomsKey key,
) async {
  final (data, meta) = await client.classroomSearch(
    campus: key.campus,
    date: key.date,
  );
  final details = <FeatureDetail>[
    for (final floor in data.floors)
      for (final room in floor.rooms)
        FeatureDetail(
          title: room.name,
          subtitle: floor.name,
          space: ClassroomRecord(
            roomId: room.id,
            name: room.name,
            floorId: room.floorId,
            floorName: floor.name,
            availableSections: room.availableSections,
            queryDate: key.date,
            campus: key.campus,
          ),
          fields: bridgeCompactFields(<FeatureField?>[
            bridgeField('楼层', floor.name),
            bridgeField('可用节次', room.availableSections),
          ]),
        ),
  ];
  return bridgeCountResult(
    details.length,
    '间空教室',
    details: details,
    resolvedRoute: meta.route,
  );
}
