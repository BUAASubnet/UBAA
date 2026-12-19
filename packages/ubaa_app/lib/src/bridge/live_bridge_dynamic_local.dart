import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../store/resource_keys.dart';
import 'assignments/projection.dart';
import 'features/academic/graduate_projection.dart';
import 'features/cgyy/projection.dart';
import 'features/spoc/judge_scan_projection.dart';
import 'features/spoc/projection.dart';
import 'features/academic/projection.dart';
import 'support/mapping.dart';

Future<Object?> readLiveLocalDynamicSlot(
  BridgeClient client,
  DynamicResourceKey key, {
  String accountId = '',
}) async {
  switch (key) {
    case ExamArrangementKey():
      final r = await client.readAcademicExamsCached(term: key.term);
      if (r == null) return null;
      return bridgeWithEvidence(
        bridgeExamsResult(
          r.data,
          key.term,
          bridgeToConnectionMode(r.sourceRoute),
        ),
        bridgePersistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case GradesTermKey():
      final r = await client.readAcademicGradesCached(term: key.term);
      if (r == null) return null;
      return bridgeWithEvidence(
        bridgeGradesResult(
          r.data,
          key.term,
          bridgeToConnectionMode(r.sourceRoute),
        ),
        bridgePersistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
        incomplete: !r.data.complete,
      );
    case GradesOverviewKey():
      final r = await client.readAcademicGradesOverviewCached();
      if (r == null) return null;
      return bridgeProjectGradeOverview(
        r.data,
        bridgeToConnectionMode(r.sourceRoute),
        evidence: bridgePersistedEvidence(
          r.fetchedAt.toInt(),
          r.complete,
          accountId,
        ),
      );
    case ScheduleWeekKey():
      final r = await client.readAcademicWeekCached(
        term: key.term,
        week: key.week,
      );
      if (r == null) return null;
      return bridgeWeekResult(
        r.data,
        bridgePersistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
        route: bridgeToConnectionMode(r.sourceRoute),
      );
    case ScheduleWeeksKey():
      final r = await client.readAcademicWeeksCached(term: key.term);
      if (r == null) return null;
      return bridgeWithEvidence(
        bridgeWeeksResult(r.data, route: bridgeToConnectionMode(r.sourceRoute)),
        bridgePersistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case SpocDetailKey():
      final r = await client.readHomeSpocDetailCached(
        assignmentId: key.assignmentId,
      );
      if (r == null) return null;
      return bridgeWithEvidence(
        bridgeMapSpocHomeDetail(r.data, bridgeToConnectionMode(r.sourceRoute)),
        bridgePersistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case JudgeSummariesKey():
      final r = await client.readJudgeCached(
        includeExpired: key.includeExpired,
      );
      if (r == null) return null;
      return projectCachedJudge(r, accountId: accountId);
    case JudgeDetailKey():
      final r = await client.readJudgeDetailCached(
        key: BridgeJudgeAssignmentKey(
          courseId: key.courseId,
          assignmentId: key.assignmentId,
        ),
      );
      if (r == null) return null;
      return bridgeWithEvidence(
        bridgeJudgeDetailResult(r.data, bridgeToConnectionMode(r.sourceRoute)),
        bridgePersistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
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

Future<FeatureResult?> _readCachedCgyy(
  BridgeClient client,
  CgyyKey key,
  String accountId,
) async {
  switch (key) {
    case CgyyOrdersKey():
      if (key.hangzhou) return null;
      final r = await client.readCgyyOrdersCached(
        page: key.page,
        size: key.size,
      );
      if (r == null) return null;
      return bridgeWithEvidence(
        bridgeMapCachedCgyyOrders(
          r.data,
          bridgeToConnectionMode(r.sourceRoute),
        ),
        bridgePersistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case CgyyOrderDetailKey():
      final r = await client.readCgyyDetailCached(orderId: key.orderId);
      if (r == null) return null;
      return bridgeWithEvidence(
        bridgeMapCachedCgyyDetail(
          r.data,
          bridgeToConnectionMode(r.sourceRoute),
        ),
        bridgePersistedEvidence(r.fetchedAt.toInt(), r.complete, accountId),
      );
    case CgyySitesKey():
    case CgyyDayKey():
      return null;
  }
}
