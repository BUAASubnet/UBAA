import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/home/agenda_projection.dart';
import 'package:ubaa_app/src/bridge/live_bridge_mappers.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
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

  test('mapBootstrapSnapshot 保留 uint64 最大日程指纹的有符号转换', () {
    final snapshot = BridgeBootstrapSnapshot(
      agendaChangeFingerprint: (BigInt.one << 64) - BigInt.one,
      homeSources: const [],
      homeTodos: const [],
      mutationSeq: BigInt.from(7),
      accountEpoch: BigInt.from(3),
    );
    expect(mapBootstrapSnapshot(snapshot).agendaChangeFingerprint, -1);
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
