import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/home/agenda_projection.dart';
import 'package:ubaa_app/src/bridge/live_bridge_mappers.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ubaa_app.dart' show LiveBridgeSessionClient;

final class _FinanceClient extends Fake implements BridgeClient {
  @override
  Future<(FinancePrivateReimbursements, BridgeFinanceMeta)?>
  financePrivateReimbursements({required BridgeReadMode mode}) async => (
    const FinancePrivateReimbursements(entries: [], total: 0),
    const BridgeFinanceMeta(
      read: BridgeReadMeta(
        origin: BridgeReadOrigin.online,
        route: ConnectionMode.direct,
        complete: true,
        failedSubscopes: [],
      ),
      savedForOffline: false,
      saveError: BridgeCacheFailure.capacity,
    ),
  );
}

void main() {
  test('报销在线结果完整但写入超限时不标记已保存', () async {
    final client = LiveBridgeSessionClient(
      _FinanceClient(),
      configDir: 'fixture',
    );
    final result = await client.fetchFinancePrivateReimbursements();
    expect(result.savedForOffline, isFalse);
    expect(result.saveError, CacheMaintenanceFailure.capacity);
  });

  test('空库激活已有失效水位，今日课表仍未读取', () {
    final snapshot = BridgeBootstrapSnapshot(
      todaySchedule: null,
      homeSources: const [],
      homeTodos: const [],
      mutationSeq: 1,
      accountEpoch: 1,
    );
    expect(mapBootstrapSnapshot(snapshot).todaySchedule, isNull);
  });

  test('命中当日完整空课表与部分空课表保留各自的观测', () {
    for (final complete in [false, true]) {
      final snapshot = BridgeBootstrapSnapshot(
        todaySchedule: BridgeBootstrapTodaySchedule(
          classes: const [],
          date: '2026-09-21',
          fetchedAt: 1790000000,
          complete: complete,
        ),
        homeSources: const [],
        homeTodos: const [],
        mutationSeq: 0,
        accountEpoch: 1,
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
      mutationSeq: 0,
      accountEpoch: 1,
    );
    final view = mapBootstrapSnapshot(snapshot);
    expect(view.homeTodos, isEmpty);
    expect(view.homeOverlayFailure, AgendaFailure.unavailable);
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
