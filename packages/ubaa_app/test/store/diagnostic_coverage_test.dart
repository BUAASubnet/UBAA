import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('每个功能至少通过一个真实槽位验证最终报告，来源和路线不被并发读取覆盖', () async {
    final client = FakeBridgeSessionClient()
      ..onFetchCoreSlot = (_, _, _) async => throw const BackendException(
        UbaaErrorCode.timeout,
        resolvedRoute: ConnectionMode.direct,
      );
    client.onFetchDynamicSlot = (_, _, _) async => throw const BackendException(
      UbaaErrorCode.networkError,
      resolvedRoute: ConnectionMode.webVpn,
    );
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    const core = {
      CoreSlotId.scheduleToday: FeatureId.schedule,
      CoreSlotId.grades: FeatureId.grades,
      CoreSlotId.exams: FeatureId.exam,
      CoreSlotId.signinToday: FeatureId.signin,
      CoreSlotId.cgyyOrders: FeatureId.cgyy,
      CoreSlotId.bykcChosen: FeatureId.bykc,
      CoreSlotId.evaluation: FeatureId.evaluation,
      CoreSlotId.ygdk: FeatureId.ygdk,
      CoreSlotId.judgeSummaries: FeatureId.judge,
      CoreSlotId.spocAssignments: FeatureId.spoc,
    };
    final dynamicKeys = <DynamicResourceKey, FeatureId>{
      const ClassroomsKey(campus: 1, date: 'PRIVATE'): FeatureId.classroom,
      const LibbookLibrariesKey('PRIVATE'): FeatureId.libbook,
      const CgyyOrdersKey(hangzhou: true): FeatureId.hangzhouCgyy,
    };
    expect([
      ...core.values,
      ...dynamicKeys.values,
    ], unorderedEquals(FeatureId.values));
    await Future.wait([
      for (final key in core.keys) store.refreshCoreSlot(key),
      for (final key in dynamicKeys.keys)
        switch (key) {
          ClassroomsKey() =>
            store.refreshDynamicSlot<ReadResult<BridgeClassroomQuery>>(
              key,
              forceRefresh: true,
            ),
          LibbookLibrariesKey() =>
            store.refreshDynamicSlot<ReadResult<List<LibBookLibrary>>>(
              key,
              forceRefresh: true,
            ),
          CgyyOrdersKey() =>
            store.refreshDynamicSlot<ReadResult<CgyyOrdersPage>>(
              key,
              forceRefresh: true,
            ),
          _ => throw StateError('缺少槽位测试类型'),
        },
    ]);
    for (final feature in FeatureId.values) {
      final record = store.diagnostics.records.singleWhere(
        (r) => r.feature == feature,
      );
      final row =
          (jsonDecode(
                    store.diagnostics.exportText(issueId: record.issueId),
                  )['events']
                  as List)
              .single;
      expect(row['feature'], feature.wireName);
      expect(
        row['route'],
        core.containsValue(feature)
            ? ConnectionMode.direct.name
            : ConnectionMode.webVpn.name,
      );
    }
    expect(store.diagnostics.exportText(), isNot(contains('PRIVATE')));
  });
  test('取消后迟到的失败不进入诊断，合并请求只记录一次', () async {
    final gate = Completer<Object?>();
    final started = Completer<void>();
    final client = FakeBridgeSessionClient()
      ..onFetchCoreSlot = (_, _, _) {
        started.complete();
        return gate.future;
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    final pending = store.refreshCoreSlot(CoreSlotId.grades);
    await started.future;
    store.grades.cancelInFlight();
    gate.completeError(StateError('PRIVATE'));
    await pending;
    expect(store.diagnostics.records, isEmpty);
    client.onFetchCoreSlot = (_, _, _) async =>
        throw const BackendException(UbaaErrorCode.timeout);
    await Future.wait([
      store.refreshCoreSlot(CoreSlotId.grades),
      store.refreshCoreSlot(CoreSlotId.grades),
    ]);
    expect(store.diagnostics.records.single.count, 1);
  });
  test('教室详情动态槽位归类到classroom且诊断不泄露房间和日期参数', () async {
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (_, _, _) async => throw const BackendException(
        UbaaErrorCode.networkError,
        resolvedRoute: ConnectionMode.direct,
      );
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    const key = ClassroomDetailKey(
      campus: 1,
      floorId: 'PRIVATE-FLOOR',
      roomId: 'PRIVATE-ROOM',
      date: '2026-12-28',
    );
    await store.refreshDynamicSlot<ReadResult<ClassroomDetail>>(
      key,
      forceRefresh: true,
    );
    final record = store.diagnostics.records.single;
    expect(record.feature, FeatureId.classroom);
    final text = store.diagnostics.exportText(issueId: record.issueId);
    expect(text, isNot(contains('PRIVATE-FLOOR')));
    expect(text, isNot(contains('PRIVATE-ROOM')));
    expect(text, isNot(contains('2026-12-28')));
  });
}
