import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../store/resource_keys.dart';
import 'assignments/projection.dart';
import 'bhpan/projection.dart';
import 'bridge_adapter.dart';
import 'features/academic/graduate_projection.dart';
import 'features/bykc/projection.dart';
import 'features/cgyy/projection.dart';
import 'features/libbook/projection.dart';
import 'features/spoc/projection.dart';
import 'features/ygdk/projection.dart';
import 'live_bridge_reads.dart';
import 'support/mapping.dart';

Future<Object?> fetchLiveDynamicSlot(
  BridgeClient client,
  DynamicResourceKey key, {
  bool forceRefresh = false,
  RequestCancellation? cancellation,
}) {
  switch (key) {
    case LibbookLibrariesKey():
    case LibbookAreasKey():
    case LibbookAreaDetailKey():
    case LibbookSeatsKey():
    case LibbookBookingsKey():
      return _fetchDynamicLibbook(client, key);
    case CgyySitesKey():
    case CgyyDayKey():
    case CgyyOrderDetailKey():
    case CgyyOrdersKey():
      return _fetchDynamicCgyy(client, key);
    case BhpanDirKey():
    case BykcCoursesKey():
    case BykcCourseDetailKey():
    case BykcStatisticsKey():
    case BykcProfileKey():
    case BykcChosenDetailKey():
    case LibraryLoansKey():
    case CloudPrintKey():
      return _fetchDynamicLifeService(client, key);
    case ClassroomsKey():
    case ScheduleWeekKey():
    case ScheduleWeeksKey():
    case ExamArrangementKey():
    case GradesTermKey():
    case GradesOverviewKey():
    case SpocDetailKey():
    case JudgeSummariesKey():
    case JudgeDetailKey():
    case YgdkRecordsKey():
      return _fetchDynamicStudy(client, key, forceRefresh: forceRefresh);
  }
}

Future<Object?> _fetchDynamicLibbook(
  BridgeClient client,
  DynamicResourceKey key,
) async {
  switch (key) {
    case LibbookLibrariesKey():
      final r = await client.libbookLibraries(day: key.day);
      return bridgeProjectLibbookLibraries(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
        key.day,
        const FeatureQuery(),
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
        key.day,
        FeatureQuery(
          view: FeatureQueryView.libbookAreas,
          premisesId: key.premisesId,
          storeyId: key.storeyId,
        ),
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
        key.day,
        FeatureQuery(
          view: FeatureQueryView.libbookSeats,
          areaId: key.areaId,
          segment: key.segment,
          startTime: key.startTime,
          endTime: key.endTime,
        ),
      );
    case LibbookBookingsKey():
      final r = await client.libbookBookings(page: key.page, limit: key.limit);
      return bridgeProjectLibbookBookings(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
        bridgeDateOnly(DateTime.now()),
        FeatureQuery(
          view: FeatureQueryView.libbookBookings,
          page: key.page,
          size: key.limit,
        ),
      );
    case CgyySitesKey():
    case CgyyDayKey():
    case CgyyOrderDetailKey():
    case CgyyOrdersKey():
    case BhpanDirKey():
    case BykcCoursesKey():
    case BykcCourseDetailKey():
    case BykcStatisticsKey():
    case BykcProfileKey():
    case BykcChosenDetailKey():
    case ClassroomsKey():
    case ScheduleWeekKey():
    case ScheduleWeeksKey():
    case ExamArrangementKey():
    case GradesTermKey():
    case GradesOverviewKey():
    case SpocDetailKey():
    case JudgeSummariesKey():
    case JudgeDetailKey():
    case YgdkRecordsKey():
    case LibraryLoansKey():
    case CloudPrintKey():
      return null;
  }
}

Future<Object?> _fetchDynamicCgyy(
  BridgeClient client,
  DynamicResourceKey key,
) async {
  switch (key) {
    case CgyySitesKey():
      final today = bridgeDateOnly(homeCampusTime(DateTime.now()));
      if (key.hangzhou) {
        final r = await client.hangzhouCgyySites();
        return bridgeProjectHangzhouCgyySites(
          r.data,
          bridgeToConnectionMode(r.route.resolvedRoute),
          today,
        );
      }
      final r = await client.cgyySites();
      return bridgeProjectCgyySites(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
        today,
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
      return bridgeMapCgyyOrdersResult(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case LibbookLibrariesKey():
    case LibbookAreasKey():
    case LibbookAreaDetailKey():
    case LibbookSeatsKey():
    case LibbookBookingsKey():
    case BhpanDirKey():
    case BykcCoursesKey():
    case BykcCourseDetailKey():
    case BykcStatisticsKey():
    case BykcProfileKey():
    case BykcChosenDetailKey():
    case ClassroomsKey():
    case ScheduleWeekKey():
    case ScheduleWeeksKey():
    case ExamArrangementKey():
    case GradesTermKey():
    case GradesOverviewKey():
    case SpocDetailKey():
    case JudgeSummariesKey():
    case JudgeDetailKey():
    case YgdkRecordsKey():
    case LibraryLoansKey():
    case CloudPrintKey():
      return null;
  }
}

Future<Object?> _fetchDynamicLifeService(
  BridgeClient client,
  DynamicResourceKey key,
) async {
  switch (key) {
    case BhpanDirKey():
      final r = await client.bhpanRead(
        query: BridgeBhpanQuery(
          view: key.dirId.isEmpty
              ? BridgeBhpanReadView.personalRoot
              : BridgeBhpanReadView.list,
          target: key.dirId.isEmpty ? null : key.dirId,
        ),
      );
      return bhpanPage(r);
    case BykcCoursesKey():
      final r = await client.bykcCourseCatalog(
        page: key.page,
        size: key.size,
        all: key.all,
      );
      return bridgeProjectBykcCatalog(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
        requestedPage: key.page,
        requestedSize: key.size,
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
    case LibraryLoansKey():
      return _fetchDynamicLibraryLoans(client);
    case CloudPrintKey():
      return _fetchDynamicCloudPrint(client, key);
    case LibbookLibrariesKey():
    case LibbookAreasKey():
    case LibbookAreaDetailKey():
    case LibbookSeatsKey():
    case LibbookBookingsKey():
    case CgyySitesKey():
    case CgyyDayKey():
    case CgyyOrderDetailKey():
    case CgyyOrdersKey():
    case ClassroomsKey():
    case ScheduleWeekKey():
    case ScheduleWeeksKey():
    case ExamArrangementKey():
    case GradesTermKey():
    case GradesOverviewKey():
    case SpocDetailKey():
    case JudgeSummariesKey():
    case JudgeDetailKey():
    case YgdkRecordsKey():
      return null;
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

Future<List<LibraryLoan>> _fetchDynamicLibraryLoans(BridgeClient client) async {
  final r = await client.currentLibraryLoans();
  return [
    for (final loan in r.data.entries)
      LibraryLoan(
        id: loan.id,
        title: loan.title,
        author: loan.author,
        loanDate: loan.loanDate,
        dueDate: loan.dueDate,
        renewTimes: loan.renewTimes,
        canRenewTimes: loan.canRenewTimes,
        status: LibraryLoanStatus.values[loan.status.index],
        location: loan.location,
      ),
  ];
}

Future<List<PrintDocument>> _fetchDynamicCloudPrint(
  BridgeClient client,
  CloudPrintKey key,
) async {
  final docs = await client.cloudPrintDocuments(scans: key.scans);
  return [
    for (final doc in docs)
      PrintDocument(
        id: doc.id,
        name: doc.name,
        date: doc.date,
        time: doc.time,
        expired: doc.expired,
        bytes: doc.bytes?.toInt(),
        pages: doc.pages,
        copies: doc.copies?.toInt(),
      ),
  ];
}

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
          presentation: ClassroomPresentation(
            roomId: room.id,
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

Future<Object?> _fetchDynamicStudy(
  BridgeClient client,
  DynamicResourceKey key, {
  bool forceRefresh = false,
}) async {
  switch (key) {
    case ClassroomsKey():
      return _fetchDynamicClassrooms(client, key);
    case ScheduleWeekKey():
      final r = await client.scheduleWeek(term: key.term, week: key.week);
      return bridgeWeekResult(
        r.data,
        DateTime.now(),
        true,
        true,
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
      return bridgeGradesResult(
        r.data,
        key.term,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case GradesOverviewKey():
      final r = await client.gradesOverview();
      return bridgeProjectGradeOverview(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case SpocDetailKey():
      final r = await client.spocAssignment(assignmentId: key.assignmentId);
      return bridgeMapSpocHomeDetail(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case JudgeSummariesKey():
      final r = await client.scanJudge(
        includeExpired: key.includeExpired,
        forceRefresh: forceRefresh,
      );
      final details = bridgeJudgeSummaryDetails(
        r.data,
        includeExpired: key.includeExpired,
      );
      return bridgeCountResult(
        details.length,
        '项希冀作业',
        details: details,
        resolvedRoute: bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case JudgeDetailKey():
      final r = await client.judgeAssignment(
        courseId: key.courseId,
        assignmentId: key.assignmentId,
      );
      return FeatureResult.success(
        summary: '希冀作业详情',
        details: [bridgeJudgeDetailPresentation(r.data)],
        resolvedRoute: bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case YgdkRecordsKey():
      final r = await client.ygdkRecords(page: key.page, size: key.size);
      return bridgeMapYgdkRecordsResult(
        r.data,
        bridgeToConnectionMode(r.route.resolvedRoute),
      );
    case LibbookLibrariesKey():
    case LibbookAreasKey():
    case LibbookAreaDetailKey():
    case LibbookSeatsKey():
    case LibbookBookingsKey():
    case CgyySitesKey():
    case CgyyDayKey():
    case CgyyOrderDetailKey():
    case CgyyOrdersKey():
    case BhpanDirKey():
    case BykcCoursesKey():
    case BykcCourseDetailKey():
    case BykcStatisticsKey():
    case BykcProfileKey():
    case BykcChosenDetailKey():
    case LibraryLoansKey():
    case CloudPrintKey():
      return null;
  }
}
