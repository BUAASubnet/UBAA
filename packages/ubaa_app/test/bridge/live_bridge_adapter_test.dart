import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/home/agenda_projection.dart';
import 'package:ubaa_app/src/bridge/live_bridge_mappers.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('mapBridgeEvent 完整投影所有 BridgeEventKind 事件类型', () {
    final updated = mapBridgeEvent(
      BridgeEvent(
        kind: BridgeEventKind.resourceUpdated,
        resource: 'schedule_import',
        scopeKey: 'T2',
        mutationSeq: BigInt.from(12),
        batchFinal: true,
      ),
    );
    expect(updated, isA<ResourceUpdatedEvent>());
    final r = updated as ResourceUpdatedEvent;
    expect(r.resource, 'schedule_import');
    expect(r.scopeKey, 'T2');
    expect(r.mutationSeq, 12);
    expect(r.batchFinal, isTrue);

    final reconcile = mapBridgeEvent(
      BridgeEvent(
        kind: BridgeEventKind.resourceNeedsRefresh,
        resource: 'evaluation',
        mutationSeq: BigInt.from(18),
      ),
    );
    expect((reconcile as ResourceNeedsRefreshEvent).resource, 'evaluation');
    expect(reconcile.mutationSeq, 18);

    final l0b = mapBridgeEvent(
      const BridgeEvent(
        kind: BridgeEventKind.requestL0BCredential,
        requestId: 'req-42',
      ),
    );
    expect((l0b as RequestL0bCredentialEvent).requestId, 'req-42');

    final interact = mapBridgeEvent(
      const BridgeEvent(
        kind: BridgeEventKind.authNeedsInteraction,
        reason: '需要短信验证',
      ),
    );
    expect((interact as AuthNeedsInteractionEvent).reason, '需要短信验证');

    final session = mapBridgeEvent(
      const BridgeEvent(
        kind: BridgeEventKind.sessionChanged,
        route: BridgeConnectionMode.webVpn,
        authenticated: true,
      ),
    );
    expect((session as SessionChangedEvent).route, ConnectionMode.webvpn);
    expect(session.authenticated, isTrue);

    final progress =
        mapBridgeEvent(
              const BridgeEvent(
                kind: BridgeEventKind.scheduleImportProgress,
                scheduleImport: BridgeScheduleImportProgress(
                  term: 'T2',
                  completedWeeks: 1,
                  totalWeeks: 20,
                ),
              ),
            )
            as ScheduleImportProgressEvent;
    expect(
      (progress.term, progress.completedWeeks, progress.totalWeeks),
      ('T2', 1, 20),
    );

    final invalidated = mapBridgeEvent(
      const BridgeEvent(
        kind: BridgeEventKind.accountInvalidated,
        reason: 'revoked',
      ),
    );
    expect((invalidated as AccountInvalidatedEvent).reason, 'revoked');
  });

  test('空库激活已有失效水位，今日课表仍未读取', () {
    final snapshot = BridgeBootstrapSnapshot(
      todaySchedule: null,
      homeSources: const [],
      homeTodos: const [],
      mutationSeq: BigInt.one,
      accountEpoch: BigInt.one,
      agendaChangeFingerprint: BigInt.zero,
    );
    expect(mapBootstrapSnapshot(snapshot).todaySchedule, isNull);
  });

  test('命中当日完整空课表与部分空课表保留各自的观测', () {
    for (final complete in [false, true]) {
      final snapshot = BridgeBootstrapSnapshot(
        todaySchedule: BridgeCachedTodaySchedule(
          classes: const [],
          date: '2026-09-21',
          fetchedAt: 1790000000,
          complete: complete,
        ),
        homeSources: const [],
        homeTodos: const [],
        mutationSeq: BigInt.zero,
        accountEpoch: BigInt.one,
        agendaChangeFingerprint: BigInt.zero,
      );
      final schedule = mapBootstrapSnapshot(snapshot).todaySchedule!;
      expect(schedule.isEmpty, complete);
      expect(schedule.error == null, complete);
      expect(schedule.evidence!.scopeDate, '2026-09-21');
      expect(
        schedule.evidence!.fetchedAt.millisecondsSinceEpoch,
        1790000000000,
      );
    }
  });

  test('日程库尚未打开时不发布未核对的在线待办', () async {
    final view = await projectLiveHomeTodos(
      HomeTodoRequest(
        snapshots: const {},
        now: DateTime.utc(2026, 12, 8),
        accountId: 'fixture-user',
      ),
    );
    expect(view.overlayFailure, AgendaFailure.inactive);
    expect(view.todos, isEmpty);
  });

  test('日程覆盖失败的冷快照不展示未经核对的学校待办', () {
    final snapshot = BridgeBootstrapSnapshot(
      homeSources: const [],
      homeTodos: [schoolTodo(BridgeAgendaFeature.spoc, '未核对的学校待办', 'todo')],
      overlayFailure: BridgeAgendaFailure.unavailable,
      mutationSeq: BigInt.zero,
      accountEpoch: BigInt.one,
      agendaChangeFingerprint: BigInt.zero,
    );
    final view = mapBootstrapSnapshot(snapshot);
    expect(view.homeTodos, isEmpty);
    expect(view.homeOverlayFailure, AgendaFailure.unavailable);
  });

  test('mapBootstrapSnapshot 同步投影今日课表、周课表、待办预览与资料', () {
    final fetchedAt = DateTime.utc(2026, 9, 21, 8, 0);
    final snapshot = BridgeBootstrapSnapshot(
      agendaChangeFingerprint: (BigInt.one << 64) - BigInt.one,
      todaySchedule: const BridgeCachedTodaySchedule(
        date: "2026-09-21",
        fetchedAt: 1790000000,
        complete: true,
        classes: <BridgeTodayClass>[
          BridgeTodayClass(
            bizName: '计算机组成',
            place: 'J3-101',
            time: '08:00-09:35',
            shortName: '计组',
          ),
        ],
      ),
      homeSources: const [],
      homeTodos: [schoolTodo(BridgeAgendaFeature.spoc, '作业一', 'todo-1')],
      maskedProfile: const BridgeUserProfile(
        username: '2020***001',
        name: '同学',
      ),
      campusProfile: const BridgePortalProfile(
        identity: '本科生',
        department: '计算机学院',
        fetchedAt: 1790000000,
      ),
      mutationSeq: BigInt.from(7),
      accountEpoch: BigInt.from(3),
    );

    final mapped = mapBootstrapSnapshot(
      snapshot,
      fetchedAt: fetchedAt,
      accountId: 'acc-1',
    );
    expect(mapped.agendaChangeFingerprint, -1);
    expect(mapped.todaySchedule!.details.single.title, '计算机组成');
    expect(mapped.todaySchedule!.evidence?.origin, DataOrigin.persisted);
    expect(mapped.todaySchedule!.evidence?.accountId, 'acc-1');
    expect(mapped.homeTodos.single.feature, FeatureId.spoc);
    expect(mapped.maskedProfile?.username, '2020***001');
    expect(mapped.campusProfile?.department, '计算机学院');
    expect(mapped.mutationSeq, 7);
    expect(mapped.accountEpoch, 3);
  });

  test('冷启动共用日程导航投影，评教结果保留各提交状态', () {
    final snapshot = BridgeBootstrapSnapshot(
      agendaChangeFingerprint: BigInt.from(9),
      todaySchedule: null,
      homeSources: const [],
      homeTodos: [
        schoolTodo(BridgeAgendaFeature.spoc, 'SPOC 实验', 'assign-9'),
        schoolTodo(
          BridgeAgendaFeature.judge,
          '希冀作业',
          'assign-2',
          courseId: 'course-1',
        ),
        const BridgeAgendaEntry(
          timing: BridgeAgendaTiming(kind: BridgeAgendaTimingKind.undated),
          soon: false,
          completed: false,
          hidden: false,
          local: BridgeAgendaOccurrence(
            itemId: 'local-1',
            recurrenceId: 'local-1',
            content: BridgeAgendaContent(
              kind: BridgeAgendaKind.task,
              title: '自建待办',
              allDay: false,
            ),
            overridden: false,
          ),
        ),
      ],
      mutationSeq: BigInt.from(1),
      accountEpoch: BigInt.from(1),
    );
    final mapped = mapBootstrapSnapshot(snapshot, accountId: 'acc-nav');
    expect(mapped.homeTodos[0].navigation?.feature, FeatureId.spoc);
    expect(
      mapped.homeTodos[0].navigation?.query.view,
      FeatureQueryView.spocDetail,
    );
    expect(mapped.homeTodos[0].navigation?.query.assignmentId, 'assign-9');

    expect(mapped.homeTodos[1].navigation?.feature, FeatureId.judge);
    expect(
      mapped.homeTodos[1].navigation?.query.view,
      FeatureQueryView.judgeDetail,
    );
    expect(mapped.homeTodos[1].navigation?.query.courseId, 'course-1');
    expect(mapped.homeTodos[1].navigation?.query.assignmentId, 'assign-2');

    expect(mapped.homeTodos[2].navigation, isNull);
    expect(mapped.homeTodos[2].title, '自建待办');

    for (final (rawOutcome, outcome, success) in [
      (
        BridgeEvaluationCourseOutcome.success,
        EvaluationCourseOutcome.success,
        true,
      ),
      (
        BridgeEvaluationCourseOutcome.outcomeUnknown,
        EvaluationCourseOutcome.outcomeUnknown,
        false,
      ),
    ]) {
      final action = mapBridgeActionResult(
        WriteOperation.evaluationSubmitCourses,
        BridgeActionResult(
          success: success,
          message: success ? '成功' : '结果未知',
          evaluationResult: BridgeEvaluationBatchResult(
            outcomeUnknown: !success,
            stoppedForUpdate: false,
            success: success,
            items: [
              BridgeEvaluationCourseResult(
                target: const BridgeEvaluationSubmitTarget(
                  rwid: 'r1',
                  wjid: 'w1',
                  kcdm: 'k1',
                ),
                courseName: '高等数学',
                outcome: rawOutcome,
                message: success ? '成功' : '评教提交结果未知',
              ),
            ],
          ),
        ),
      );
      expect(action.evaluationResult?.outcomeUnknown, !success);
      expect(action.evaluationResult?.items.single.outcome, outcome);
    }
  });
}

BridgeAgendaEntry schoolTodo(
  BridgeAgendaFeature feature,
  String title,
  String id, {
  String? courseId,
}) {
  const timing = BridgeAgendaTiming(kind: BridgeAgendaTimingKind.undated);
  return BridgeAgendaEntry(
    timing: timing,
    soon: false,
    completed: false,
    hidden: false,
    school: BridgeSchoolAgendaItem(
      key: BridgeSchoolAgendaKey(source: feature.name, upstreamId: id),
      timing: timing,
      title: title,
      subtitle: '',
      statusLabel: '待办',
      upstreamStatus: BridgeAgendaUpstreamStatus(
        feature: feature,
        completed: false,
      ),
      navigation: BridgeAgendaNavigation(
        feature: feature,
        assignmentId: id,
        courseId: courseId,
      ),
      homeTodo: true,
    ),
  );
}
