import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/home/agenda_projection.dart';
import 'package:ubaa_app/src/bridge/live_bridge_mappers.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show DormitorySnapshot;
import 'package:ubaa_bindings/ubaa_bindings.dart' hide DormitorySnapshot;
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

final class _DormitoryClient extends Fake implements BridgeClient {
  @override
  Future<(rust.DormitorySnapshot, BridgeDormitoryMeta)>
  dormitorySnapshot() async => (
    const rust.DormitorySnapshot(
      dormitory: DormitoryInfo(
        campus: '沙河校区',
        area: '西区',
        building: '测试03公寓',
        floor: '2层',
        room: '250Z',
        bed: '3号床',
        bedCode: 'fixture-bed-code',
      ),
      meters: [],
      meterNotice: '空调电表不唯一，请人工核对；照明电表不唯一，请人工核对',
    ),
    const BridgeDormitoryMeta(
      read: BridgeReadMeta(
        origin: BridgeReadOrigin.online,
        route: ConnectionMode.direct,
        complete: false,
        failedSubscopes: [],
      ),
      meterError: BridgeError(
        code: BridgeErrorCode.upstreamChanged,
        kind: BridgeErrorKind.upstream,
        retryable: false,
        message: '宿舍电表未能唯一匹配',
        resolvedRoute: ConnectionMode.direct,
        diagnosticJson:
            '{"source":"crates/ubaa_core/src/features/dormitory/parser.rs:326","stage":"meter_match","reason":"both_meters_ambiguous"}',
      ),
    ),
  );
}

void main() {
  test('宿舍快照适配器保留电表匹配诊断错误与实际路线', () async {
    final client = LiveBridgeSessionClient(
      _DormitoryClient(),
      configDir: 'fixture',
    );
    final snapshot = await client.fetchDormitorySnapshot();
    expect(snapshot.route, ConnectionMode.direct);
    expect(snapshot.meterNotice, '空调电表不唯一，请人工核对；照明电表不唯一，请人工核对');
    final error = snapshot.meterError;
    expect(error, isNotNull);
    expect(error!.code, UbaaErrorCode.upstreamChanged);
    expect(error.title, '电表匹配不唯一');
    expect(error.resolvedRoute, ConnectionMode.direct);
    expect(error.diagnostic?.stage, 'meter_match');
    expect(error.diagnostic?.reason, 'both_meters_ambiguous');
  });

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
