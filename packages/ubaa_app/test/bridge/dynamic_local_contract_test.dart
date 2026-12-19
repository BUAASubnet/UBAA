import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/live_bridge_dynamic_local.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

const _route = BridgeConnectionMode.direct;
const _time = 1796601600;

void main() {
  test('学期成绩缓存保留部分失败和原始读取证据', () async {
    final client = _CachedClient(
      #readAcademicGradesCached,
      Future.value(
        const BridgeCachedAcademicGrades(
          data: BridgeGradeData(termCode: 'T2', grades: [], complete: false),
          sourceRoute: BridgeConnectionMode.webVpn,
          fetchedAt: _time,
          complete: false,
        ),
      ),
    );
    final result =
        await readLiveLocalDynamicSlot(
              client,
              const GradesTermKey('T2'),
              accountId: 'fixture',
            )
            as FeatureResult;
    expect(result.error?.code, UbaaErrorCode.upstreamUnavailable);
    expect(result.evidence?.origin, DataOrigin.persisted);
    expect(result.evidence?.complete, isFalse);
    expect(result.resolvedRoute, ConnectionMode.webvpn);
    expect(client.arguments, {#term: 'T2'});
  });

  test('座位读取、展示与预约动作使用同一分区、日期和时段', () async {
    final client = _CachedClient(
      #libbookSeats,
      Future.value(
        const BridgeRoutedLibBookSeats(
          data: [
            BridgeLibBookSeat(
              id: 'seat',
              name: '窗口',
              no: '23',
              statusName: '可预约',
              reserveEligibility: BridgeActionEligibility.allowed,
              reserveTarget: 'target',
            ),
          ],
          route: BridgeRouteDecision(
            initialRoute: _route,
            resolvedRoute: _route,
            network: BridgeNetworkState.campus,
            usedFallback: false,
          ),
        ),
      ),
    );
    final store = ResourceStore();
    addTearDown(store.dispose);
    final target = FeatureTargets(store, DateTime.now).resolve(
      FeatureId.libbook,
      FeatureQuery(
        view: FeatureQueryView.libbookSeats,
        areaId: 'area',
        date: DateTime(2026, 12, 28),
        segment: '上午',
        startTime: '08:00',
        endTime: '10:00',
      ),
    );
    final session = LiveBridgeSessionClient(client, configDir: 'fixture');
    final result =
        await session.fetchDynamicSlot(target as LibbookSeatsKey)
            as FeatureResult;
    final detail = result.details.single;
    final seat = detail.presentation! as LibbookSeatPresentation;
    final action = detail.action<LibbookReserveAction>()!;
    expect(client.arguments, {
      #areaId: 'area',
      #day: '2026-12-28',
      #startTime: '08:00',
      #endTime: '10:00',
    });
    expect(
      (seat.areaId, seat.queryDate, seat.segment, seat.startTime, seat.endTime),
      ('area', '2026-12-28', '上午', '08:00', '10:00'),
    );
    expect(
      (
        action.areaId,
        action.day,
        action.segment,
        action.startTime,
        action.endTime,
        action.seatId,
      ),
      ('area', '2026-12-28', '上午', '08:00', '10:00', 'target'),
    );
  });

  final records = <DynamicResourceKey, (Symbol, Object)>{
    const ExamArrangementKey('T1'): (
      #readAcademicExamsCached,
      Future.value(
        const BridgeCachedAcademicExams(
          data: BridgeExamArrangement(arranged: [], notArranged: []),
          sourceRoute: _route,
          fetchedAt: _time,
          complete: true,
        ),
      ),
    ),
    const GradesTermKey('T1'): (
      #readAcademicGradesCached,
      Future.value(
        const BridgeCachedAcademicGrades(
          data: BridgeGradeData(termCode: 'T1', grades: [], complete: true),
          sourceRoute: _route,
          fetchedAt: _time,
          complete: true,
        ),
      ),
    ),
    const GradesOverviewKey(): (
      #readAcademicGradesOverviewCached,
      Future.value(
        const BridgeCachedAcademicGradesOverview(
          data: BridgeGradeOverview(graduate: false, grades: [], terms: []),
          sourceRoute: _route,
          fetchedAt: _time,
          complete: true,
        ),
      ),
    ),
    const ScheduleWeekKey(term: 'T1', week: 1): (
      #readAcademicWeekCached,
      Future.value(
        const BridgeCachedAcademicWeek(
          data: BridgeWeeklySchedule(
            arrangedList: [],
            sectionTimes: [],
            code: 'T1',
            name: '学期',
          ),
          sourceRoute: _route,
          fetchedAt: _time,
          complete: true,
        ),
      ),
    ),
    const ScheduleWeeksKey('T1'): (
      #readAcademicWeeksCached,
      Future.value(
        const BridgeCachedAcademicWeeks(
          data: [],
          sourceRoute: _route,
          fetchedAt: _time,
          complete: true,
        ),
      ),
    ),
    const SpocDetailKey('a-1'): (
      #readHomeSpocDetailCached,
      Future.value(
        const BridgeCachedHomeSpocDetail(
          data: BridgeSpocAssignmentDetail(
            submitModes: [],
            allowedExtensions: [],
            isGroupAssignment: false,
            assignmentId: 'a-1',
            courseId: 'c-1',
            courseName: '课程',
            title: '作业',
            submissionStatus: BridgeSpocSubmissionStatus.unsubmitted,
            submissionStatusText: '未提交',
          ),
          sourceRoute: _route,
          fetchedAt: _time,
          complete: true,
        ),
      ),
    ),
    const JudgeSummariesKey(includeExpired: false): (
      #readJudgeCached,
      Future.value(
        const BridgeCachedJudge(
          data: [],
          includeExpired: false,
          failedSubscopes: [],
          sourceRoute: _route,
          fetchedAt: _time,
          complete: true,
        ),
      ),
    ),
    const JudgeDetailKey(courseId: 'c-1', assignmentId: 'j-1'): (
      #readJudgeDetailCached,
      Future.value(
        const BridgeCachedJudgeDetail(
          data: BridgeJudgeAssignmentDetail(
            courseId: 'c-1',
            courseName: '课程',
            assignmentId: 'j-1',
            title: '作业',
            totalProblems: 0,
            submittedCount: 0,
            submissionStatus: BridgeJudgeSubmissionStatus.unsubmitted,
            submissionStatusText: '未提交',
            problems: [],
          ),
          sourceRoute: _route,
          fetchedAt: _time,
          complete: true,
        ),
      ),
    ),
    const CgyyOrdersKey(page: 1): (
      #readCgyyOrdersCached,
      Future.value(
        BridgeCachedCgyyOrdersRecord(
          data: BridgeCachedCgyyOrdersPage(
            content: [],
            totalElements: 0,
            totalPages: 0,
            size: 20,
            number: 1,
          ),
          sourceRoute: _route,
          fetchedAt: _time,
          complete: true,
        ),
      ),
    ),
    const CgyyOrderDetailKey(9): (
      #readCgyyDetailCached,
      Future.value(
        const BridgeCachedCgyyDetailRecord(
          data: BridgeCachedCgyyOrder(
            id: 9,
            state: BridgeCgyyOrderState.unknown,
          ),
          sourceRoute: _route,
          fetchedAt: _time,
          complete: true,
        ),
      ),
    ),
  };

  for (final MapEntry(key: key, value: (method, cache)) in records.entries) {
    test('${key.runtimeType} 可通过生产分派水合 SQLite 记录', () async {
      expect(key.backing, ResourceBacking.sqliteBacked);
      final client = _CachedClient(method, cache);
      final result = await readLiveLocalDynamicSlot(
        client,
        key,
        accountId: 'fixture',
      );
      expect(result, isA<FeatureResult>());
      final evidence = (result as FeatureResult).evidence;
      expect(evidence?.origin, DataOrigin.persisted);
      expect(evidence?.accountId, 'fixture');
      expect(evidence?.fetchedAt.millisecondsSinceEpoch, _time * 1000);
    });
  }
}

final class _CachedClient implements BridgeClient {
  _CachedClient(this.method, this.record);
  final Symbol method;
  final Object record;
  late Map<Symbol, dynamic> arguments;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    expect(invocation.memberName, method);
    arguments = invocation.namedArguments;
    return record;
  }
}
