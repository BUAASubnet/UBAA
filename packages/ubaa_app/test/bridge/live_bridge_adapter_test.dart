import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/live_bridge_mappers.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('mapBridgeEvent 完整投影所有 BridgeEventKind 事件类型', () {
    final updated = mapBridgeEvent(
      BridgeEvent(
        kind: BridgeEventKind.resourceUpdated,
        resource: 'cgyy',
        mutationSeq: BigInt.from(12),
        batchFinal: true,
      ),
    );
    expect(updated, isA<ResourceUpdatedEvent>());
    final r = updated as ResourceUpdatedEvent;
    expect(r.resource, 'cgyy');
    expect(r.mutationSeq, 12);
    expect(r.batchFinal, isTrue);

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

    final invalidated = mapBridgeEvent(
      const BridgeEvent(
        kind: BridgeEventKind.accountInvalidated,
        reason: 'revoked',
      ),
    );
    expect((invalidated as AccountInvalidatedEvent).reason, 'revoked');
  });

  test('mapBootstrapSnapshot 同步投影今日课表、周课表、待办预览与资料', () {
    final fetchedAt = DateTime.utc(2026, 9, 21, 8, 0);
    final snapshot = BridgeBootstrapSnapshot(
      todaySchedule: const <BridgeTodayClass>[
        BridgeTodayClass(
          bizName: '计算机组成',
          place: 'J3-101',
          time: '08:00-09:35',
          shortName: '计组',
        ),
      ],
      homeTodos: const <BridgeHomeTodoPreviewItem>[
        BridgeHomeTodoPreviewItem(
          id: 'todo-1',
          title: '作业一',
          subtitle: '计算机组成',
          dueAt: '2026-09-22T12:00:00+08:00',
          completed: false,
          source: BridgeHomeTodoSource.spoc,
        ),
      ],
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
    expect(mapped.todaySchedule.details.single.title, '计算机组成');
    expect(mapped.todaySchedule.evidence?.origin, DataOrigin.persisted);
    expect(mapped.todaySchedule.evidence?.accountId, 'acc-1');
    expect(mapped.homeTodos.single.feature, FeatureId.spoc);
    expect(mapped.maskedProfile?.username, '2020***001');
    expect(mapped.campusProfile?.department, '计算机学院');
    expect(mapped.mutationSeq, 7);
    expect(mapped.accountEpoch, 3);
  });
}
