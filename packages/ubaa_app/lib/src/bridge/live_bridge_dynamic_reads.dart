import 'dart:collection';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../store/resource_keys.dart';
import 'assignments/projection.dart';
import 'features/academic/projection.dart';
import 'features/academic/graduate_projection.dart';
import 'features/bykc/projection.dart';
import 'features/cgyy/projection.dart';
import 'features/libbook/projection.dart';
import 'features/spoc/projection.dart';
import 'features/spoc/judge_scan_projection.dart';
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
      return OnlineLibraryLoans(await client.currentLibraryLoans(), accountId);
    case ClassroomsKey():
      return _fetchDynamicClassrooms(client, key);
    case ScheduleWeekKey():
      final r = await client.scheduleWeek(term: key.term, week: key.week);
      return bridgeWeekResult(
        r.data,
        DataEvidence(
          origin: DataOrigin.online,
          fetchedAt: DateTime.now(),
          complete: true,
          savedForOffline: true,
          accountId: accountId,
        ),
        route: bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case ScheduleWeeksKey():
      final r = await client.scheduleWeeks(term: key.term);
      return bridgeWeeksResult(
        r.data,
        route: bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case ExamArrangementKey():
      final r = await client.examArrangement(term: key.term);
      return bridgeExamsResult(
        r.data,
        key.term,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case GradesTermKey():
      final r = await client.grades(term: key.term);
      return bridgeOnlineRead(
        bridgeGradesResult(
          r.data,
          key.term,
          bridgeToConnectionMode(r.route.resolvedRoute),
        ),
        complete: r.data.complete,
        accountId: accountId,
      );
    case GradesOverviewKey():
      return bridgeReadGraduateGrades(client, accountId);
    case SpocDetailKey():
      final r = await client.spocAssignment(assignmentId: key.assignmentId);
      return bridgeOnlineRead(
        bridgeMapSpocHomeDetail(
          r.data,
          bridgeToConnectionMode(r.route.resolvedRoute),
        ),
        complete: r.complete,
        accountId: accountId,
      );

    case JudgeSummariesKey():
      final r = await client.scanJudge(
        includeExpired: key.includeExpired,
        forceRefresh: forceRefresh,
      );
      return projectJudgeScan(r, includeExpired: key.includeExpired);
    case JudgeDetailKey():
      final r = await client.judgeAssignment(
        courseId: key.courseId,
        assignmentId: key.assignmentId,
      );
      return bridgeJudgeDetailResult(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case YgdkRecordsKey():
      final r = await client.ygdkRecords(
        page: key.page,
        size: key.size,
        classifyId: key.classifyId,
      );
      return bridgeMapYgdkRecordsResult(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
  }
}

Future<FeatureResult> _fetchLibbook(
  BridgeClient client,
  LibbookKey key,
  String accountId,
) async {
  switch (key) {
    case LibbookLibrariesKey():
      final r = await client.libbookLibraries(day: key.day);
      return bridgeProjectLibbookLibraries(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
        key,
      );
    case LibbookAreasKey():
      final r = await client.libbookAreas(
        premisesId: key.premisesId,
        storeyId: key.storeyId,
        day: key.day,
      );
      return bridgeProjectLibbookAreas(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
        key,
      );
    case LibbookAreaDetailKey():
      final r = await client.libbookAreaSchedule(areaId: key.areaId);
      return bridgeProjectLibbookSchedule(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case LibbookSeatsKey():
      final r = await client.libbookSeats(
        areaId: key.areaId,
        day: key.day,
        startTime: key.startTime,
        endTime: key.endTime,
      );
      return bridgeProjectLibbookSeats(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
        key,
      );
    case LibbookBookingsKey():
      final r = await client.libbookBookings(page: key.page, limit: key.limit);
      return bridgeOnlineRead(
        bridgeProjectLibbookBookings(
          r.data,
          bridgeToConnectionMode(r.route.resolvedRoute),
        ),
        complete: r.data.complete,
        accountId: accountId,
      );
  }
}

Future<FeatureResult> _fetchCgyy(
  BridgeClient client,
  CgyyKey key,
  String accountId,
) async {
  switch (key) {
    case CgyySitesKey():
      final today = homeDateKey(homeCampusTime(DateTime.now()));
      final result = key.hangzhou
          ? await client.hangzhouCgyySites()
          : await client.cgyySites();
      final sites = bridgeProjectCgyySites(
        result.data,
        bridgeToConnectionMode(result.route.resolvedRoute),
        today,
        key,
      );
      return key.hangzhou
          ? sites
          : bridgeOnlineRead(
              sites,
              complete: result.complete,
              accountId: accountId,
            );
    case CgyyDayKey():
      final r = key.hangzhou
          ? await client.hangzhouCgyyDayInfo(siteId: key.siteId, date: key.date)
          : await client.cgyyDayInfo(siteId: key.siteId, date: key.date);
      return bridgeMapCgyyDayInfo(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CgyyOrderDetailKey():
      final r = await client.cgyyOrderDetail(id: key.orderId);
      return bridgeMapCgyyOrderDetailResult(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case CgyyOrdersKey():
      if (key.hangzhou) {
        final r = await client.hangzhouCgyyOrders(
          page: key.page,
          size: key.size,
        );
        return bridgeMapHangzhouCgyyOrdersResult(
          r.data,
          bridgeToConnectionMode(r.route.resolvedRoute),
        );
      }
      final r = await client.cgyyOrders(page: key.page, size: key.size);
      return bridgeOnlineRead(
        bridgeMapCgyyOrdersResult(
          r.data,
          bridgeToConnectionMode(r.route.resolvedRoute),
        ),
        complete: r.data.complete,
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
      final r = await client.bykcCourseCatalog(
        page: key.page,
        size: key.size,
        all: key.all,
      );
      return bridgeOnlineRead(
        bridgeProjectBykcCatalog(
          r.data,
          bridgeToConnectionMode(r.route.resolvedRoute),
          key,
        ),
        complete: r.data.complete,
        accountId: accountId,
      );
    case BykcCourseDetailKey():
      if (key.full) {
        final r = await client.bykcCourseFullDetail(id: key.courseId);
        return bridgeProjectBykcFullDetail(
          r.data,
          bridgeToConnectionMode(r.route.resolvedRoute),
        );
      }
      final r = await client.bykcCourseDetail(id: key.courseId);
      return bridgeProjectBykcDetail(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case BykcStatisticsKey():
      final r = await client.bykcStatistics();
      return bridgeProjectBykcStatistics(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case BykcProfileKey():
      final r = await client.bykcProfile();
      return bridgeProjectBykcProfile(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case BykcChosenDetailKey():
      return _fetchDynamicBykcChosenDetail(client, key);
  }
}

Future<FeatureResult> _fetchDynamicBykcChosenDetail(
  BridgeClient client,
  BykcChosenDetailKey key,
) async {
  final chosen = await client.bykcChosenCourses();
  final route = bridgeToConnectionMode(chosen.route.resolvedRoute);
  final full = await client.bykcCourseFullDetail(id: key.courseId);
  final fullPresentation = bridgeBykcCoursePresentation(
    full.data.course.course,
    isDetail: true,
    catalog: full.data.course,
    supplement: bridgeBykcSupplement(full.data),
  );
  return bridgeProjectBykcChosen(
    chosen.data,
    route,
    fullDetail: fullPresentation,
  );
}

/// 空列表也保留本次读取的总数、原路线和证据；现有页面继续按列表展示。
final class OnlineLibraryLoans extends UnmodifiableListView<LibraryLoan> {
  OnlineLibraryLoans(BridgeLibraryLoansResult source, String accountId)
    : route = bridgeToConnectionMode(source.route.resolvedRoute),
      evidence = DataEvidence(
        accountId: accountId,
        origin: DataOrigin.online,
        fetchedAt: DateTime.now(),
        complete: source.data.total == source.data.entries.length,
        savedForOffline: false,
      ),
      super(source.data.entries.map(bridgeLibraryLoan).toList(growable: false));
  final ConnectionMode route;
  final DataEvidence evidence;
}

LibraryLoan bridgeLibraryLoan(BridgeLibraryLoan loan) => LibraryLoan(
  id: loan.id,
  title: loan.title,
  author: loan.author,
  loanDate: loan.loanDate,
  dueDate: loan.dueDate,
  renewTimes: loan.renewTimes,
  canRenewTimes: loan.canRenewTimes,
  status: LibraryLoanStatus.values[loan.status.index],
  location: loan.location,
);

/// 固定路线列表只用于查看，不能用来确认本次订单或证明无冲突。
Future<BridgeCallerPinnedCgyyOrders> readPinnedOrders(
  BridgeClient client,
  CgyyOrdersKey key,
  BridgeConnectionMode route,
) => key.hangzhou
    ? client.hangzhouCgyyOrdersOnRoute(
        route: route,
        page: key.page,
        size: key.size,
      )
    : client.cgyyOrdersOnRoute(route: route, page: key.page, size: key.size);

Future<FeatureResult> _fetchDynamicClassrooms(
  BridgeClient client,
  ClassroomsKey key,
) async {
  final r = await client.classroomSearch(campus: key.campus, date: key.date);
  final details = <FeatureDetail>[
    for (final floor in r.data.floors)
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
    resolvedRoute: bridgeToConnectionMode(r.route.resolvedRoute),
  );
}
