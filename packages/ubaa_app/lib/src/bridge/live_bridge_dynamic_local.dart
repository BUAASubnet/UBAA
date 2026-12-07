import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../store/resource_keys.dart';
import 'assignments/projection.dart';
import 'features/academic/graduate_projection.dart';
import 'features/cgyy/projection.dart';
import 'features/spoc/projection.dart';
import 'live_bridge_reads.dart';
import 'support/mapping.dart';

Future<Object?> readLiveLocalDynamicSlot(
  BridgeClient client,
  DynamicResourceKey key, {
  String accountId = '',
}) async {
  switch (key) {
    case ExamArrangementKey():
    case GradesTermKey():
    case GradesOverviewKey():
    case ScheduleWeekKey():
    case ScheduleWeeksKey():
      return _readLocalAcademicDynamic(client, key, accountId: accountId);
    case SpocDetailKey():
    case JudgeSummariesKey():
    case JudgeDetailKey():
    case CgyyOrdersKey():
      return _readLocalFeatureDynamic(client, key, accountId: accountId);
    case LibbookLibrariesKey():
    case LibbookAreasKey():
    case LibbookAreaDetailKey():
    case LibbookSeatsKey():
    case LibbookBookingsKey():
    case CgyySitesKey():
    case CgyyDayKey():
    case CgyyOrderDetailKey():
    case BhpanDirKey():
    case BykcCoursesKey():
    case BykcCourseDetailKey():
    case BykcStatisticsKey():
    case BykcProfileKey():
    case BykcChosenDetailKey():
    case ClassroomsKey():
    case YgdkRecordsKey():
    case LibraryLoansKey():
    case CloudPrintKey():
      return null;
  }
}

DataEvidence _persistedDynamicEvidence(
  int fetchedAtSeconds,
  bool complete,
  String accountId,
) => DataEvidence(
  origin: DataOrigin.persisted,
  fetchedAt: bridgeCacheTime(fetchedAtSeconds),
  complete: complete,
  savedForOffline: true,
  accountId: accountId,
);

FeatureResult _attachDynamicEvidence(FeatureResult res, DataEvidence ev) =>
    res.isEmpty
    ? FeatureResult.empty(
        overview: res.overview,
        resolvedRoute: res.resolvedRoute,
        pagination: res.pagination,
        evidence: ev,
      )
    : FeatureResult.success(
        summary: res.summary,
        overview: res.overview,
        details: res.details,
        resolvedRoute: res.resolvedRoute,
        pagination: res.pagination,
        evidence: ev,
      );

Future<Object?> _readLocalAcademicDynamic(
  BridgeClient client,
  DynamicResourceKey key, {
  required String accountId,
}) async {
  switch (key) {
    case ExamArrangementKey():
      final r = await client.readAcademicExamsCached(term: key.term);
      if (r == null) return null;
      return _attachDynamicEvidence(
        bridgeExamsResult(
          r.data,
          key.term,
          bridgeToConnectionMode(r.sourceRoute),
        ),
        _persistedDynamicEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case GradesTermKey():
      final r = await client.readAcademicGradesCached(term: key.term);
      if (r == null) return null;
      return _attachDynamicEvidence(
        bridgeGradesResult(
          r.data,
          key.term,
          bridgeToConnectionMode(r.sourceRoute),
        ),
        _persistedDynamicEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case GradesOverviewKey():
      final r = await client.readAcademicGradesOverviewCached();
      if (r == null) return null;
      return _attachDynamicEvidence(
        bridgeProjectGradeOverview(
          r.data,
          bridgeToConnectionMode(r.sourceRoute),
        ),
        _persistedDynamicEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case ScheduleWeekKey():
      final r = await client.readAcademicWeekCached(
        term: key.term,
        week: key.week,
      );
      if (r == null) return null;
      return bridgeWeekResult(
        r.data,
        bridgeCacheTime(r.fetchedAt.toInt()),
        r.complete,
        true,
        persistedOrigin: true,
        route: bridgeToConnectionMode(r.sourceRoute),
        accountId: accountId,
      );
    case ScheduleWeeksKey():
      final r = await client.readAcademicWeeksCached(term: key.term);
      if (r == null) return null;
      return _attachDynamicEvidence(
        bridgeWeeksResult(r.data, route: bridgeToConnectionMode(r.sourceRoute)),
        _persistedDynamicEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case SpocDetailKey():
    case JudgeSummariesKey():
    case JudgeDetailKey():
    case CgyyOrdersKey():
    case LibbookLibrariesKey():
    case LibbookAreasKey():
    case LibbookAreaDetailKey():
    case LibbookSeatsKey():
    case LibbookBookingsKey():
    case CgyySitesKey():
    case CgyyDayKey():
    case CgyyOrderDetailKey():
    case BhpanDirKey():
    case BykcCoursesKey():
    case BykcCourseDetailKey():
    case BykcStatisticsKey():
    case BykcProfileKey():
    case BykcChosenDetailKey():
    case ClassroomsKey():
    case YgdkRecordsKey():
    case LibraryLoansKey():
    case CloudPrintKey():
      return null;
  }
}

Future<Object?> _readLocalFeatureDynamic(
  BridgeClient client,
  DynamicResourceKey key, {
  required String accountId,
}) async {
  switch (key) {
    case SpocDetailKey():
      final r = await client.readHomeSpocDetailCached(
        assignmentId: key.assignmentId,
      );
      if (r == null) return null;
      return _attachDynamicEvidence(
        bridgeMapSpocHomeDetail(r.data, bridgeToConnectionMode(r.sourceRoute)),
        _persistedDynamicEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case JudgeSummariesKey():
      final r = await client.readJudgeCached(
        includeExpired: key.includeExpired,
      );
      if (r == null) return null;
      final details = bridgeJudgeSummaryDetails(
        r.data,
        includeExpired: key.includeExpired,
      );
      return _attachDynamicEvidence(
        bridgeCountResult(
          details.length,
          '项希冀作业',
          details: details,
          resolvedRoute: bridgeToConnectionMode(r.sourceRoute),
        ),
        _persistedDynamicEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case JudgeDetailKey():
      final r = await client.readJudgeDetailCached(
        key: BridgeJudgeAssignmentKey(
          courseId: key.courseId,
          assignmentId: key.assignmentId,
        ),
      );
      if (r == null) return null;
      return _attachDynamicEvidence(
        FeatureResult.success(
          summary: '希冀作业详情',
          details: [bridgeJudgeDetailPresentation(r.data)],
          resolvedRoute: bridgeToConnectionMode(r.sourceRoute),
        ),
        _persistedDynamicEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case CgyyOrdersKey():
      if (key.hangzhou || key.page != 0) return null;
      final r = await client.readCgyyOrdersCached(
        page: key.page,
        size: key.size,
      );
      if (r == null) return null;
      return _attachDynamicEvidence(
        bridgeMapCgyyOrdersResult(
          bridgeCachedCgyyOrdersPage(r.data),
          bridgeToConnectionMode(r.sourceRoute),
        ),
        _persistedDynamicEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case ExamArrangementKey():
    case GradesTermKey():
    case GradesOverviewKey():
    case ScheduleWeekKey():
    case ScheduleWeeksKey():
    case LibbookLibrariesKey():
    case LibbookAreasKey():
    case LibbookAreaDetailKey():
    case LibbookSeatsKey():
    case LibbookBookingsKey():
    case CgyySitesKey():
    case CgyyDayKey():
    case CgyyOrderDetailKey():
    case BhpanDirKey():
    case BykcCoursesKey():
    case BykcCourseDetailKey():
    case BykcStatisticsKey():
    case BykcProfileKey():
    case BykcChosenDetailKey():
    case ClassroomsKey():
    case YgdkRecordsKey():
    case LibraryLoansKey():
    case CloudPrintKey():
      return null;
  }
}
