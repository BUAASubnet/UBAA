import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/store/resource_diagnostics.dart';
import 'package:ubaa_app/src/store/resource_store_helpers.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  final now = DateTime.utc(2026, 9, 21);
  final fetchedAt = now.subtract(const Duration(minutes: 5));
  const issue = UiError(
    code: UbaaErrorCode.updateRequired,
    title: '需要更新应用',
    message: appUpdateRequiredMessage,
  );

  DataEvidence evidence({
    DataOrigin origin = DataOrigin.online,
    bool complete = true,
    String? scopeDate,
  }) => DataEvidence(
    accountId: 'fixture',
    origin: origin,
    fetchedAt: fetchedAt,
    complete: complete,
    savedForOffline: true,
    scopeDate: scopeDate,
  );

  for (final key in const <DynamicResourceKey>[
    CgyyOrdersKey(),
    SpocDetailKey('a'),
    GradesTermKey('20251'),
    ScheduleWeekKey(term: '20251', week: 1),
    ScheduleWeeksKey('20251'),
  ]) {
    test('${key.runtimeType} 先显示持久化数据，仅课表在有效期内跳过在线重验', () async {
      final local = ReadResult(
        data: 1,
        evidence: evidence(origin: DataOrigin.persisted),
      );
      final online = ReadResult(data: 2, evidence: evidence());
      final client = FakeBridgeSessionClient()
        ..localDynamicData[key] = local
        ..onFetchDynamicSlot = (_, _, _) async => online;
      final store = ResourceStore(client: client, now: () => fetchedAt);
      addTearDown(store.dispose);
      final slot = store.dynamicSlot<ReadResult<int>>(key);
      await store.hydrateDynamicIfEmpty<ReadResult<int>>(key);
      final schedule = key is ScheduleWeekKey || key is ScheduleWeeksKey;
      expect(slot.value.data, same(local));
      expect(slot.value.stale, !schedule);
      final pending = store.refreshDynamicSlot<ReadResult<int>>(
        key,
        userInitiated: false,
      );
      expect(
        slot.value.activity,
        schedule ? SyncActivity.idle : SyncActivity.silentRevalidating,
      );
      expect(slot.value.data, same(local));
      await pending;
      expect(client.fetchedDynamicSlots, schedule ? isEmpty : equals([key]));
      expect(slot.value.data, same(schedule ? local : online));
      expect(slot.value.canExecuteWrites, !schedule);
    });
  }
  test('课程中心扫描部分失败时按可展示内容区分失败与部分成功', () {
    for (final items in [
      <int>[],
      [1],
    ]) {
      final status = courseHubSlotStatus(
        SlotState(
          data: ReadResult(data: items, partialError: issue),
        ),
      );
      expect(
        status.state,
        items.isEmpty
            ? CourseHubSourceState.failed
            : CourseHubSourceState.partial,
      );
      expect(status.error, same(issue));
    }
  });

  test('分页优先采用服务端的续页标记和总页数，缺失时按条数向上取整', () {
    const page = PageInfo(
      page: 1,
      size: 10,
      total: 21,
      totalPages: 2,
      hasMore: false,
    );
    expect(page.effectiveTotalPages, 2);
    expect(page.canLoadNext, isFalse);
    expect(const PageInfo(page: 2, size: 10, total: 21).canLoadNext, isTrue);
    expect(const PageInfo(page: 3, size: 10, total: 21).canLoadNext, isFalse);
    expect(const PageInfo(page: 1, size: 0, total: 0).effectiveTotalPages, 1);
  });

  test('读取按引用区分，诊断只复制带部分错误的结果', () {
    final data = <int>[1];
    final result = ReadResult(
      data: data,
      evidence: evidence(),
      resolvedRoute: ConnectionMode.direct,
      pagination: const PageInfo(page: 1, size: 10, total: 1),
    );
    expect(result, isNot(equals(result.withPartialError(null))));
    var calls = 0;
    UiError record(
      Object error,
      StackTrace stack,
      Duration? elapsed,
      bool background,
    ) {
      calls++;
      return (error as UiError).withIssueId('fixture');
    }

    expect(diagnosePartial(result, record, Duration.zero, true), same(result));
    expect(calls, 0);
    final partial = result.withPartialError(issue);
    final diagnosed = diagnosePartial(partial, record, Duration.zero, true);
    expect(calls, 1);
    expect(diagnosed, isNot(same(partial)));
    expect(partial.partialError!.issueId, isNull);
    expect(diagnosed.partialError!.issueId, 'fixture');
    expect(diagnosed.data, same(data));
    expect(diagnosed.evidence, same(result.evidence));
    expect(diagnosed.pagination, same(result.pagination));
    expect(diagnosed.resolvedRoute, ConnectionMode.direct);
  });

  test('写入要求已有新鲜、完整、无错误的结果且没有正在执行的读取', () {
    const empty = SlotState<ReadResult<int>>.initial();
    final result = ReadResult(data: 1, evidence: evidence());
    final fresh = SlotState(data: result);
    expect(fresh.canExecuteWrites, isTrue);
    expect(const SlotState(data: ReadResult(data: 1)).canExecuteWrites, isTrue);
    for (final origin in [
      DataOrigin.online,
      DataOrigin.mixed,
      DataOrigin.persisted,
    ]) {
      for (final complete in [true, false]) {
        final state = SlotState(
          data: ReadResult(
            data: 1,
            evidence: evidence(origin: origin, complete: complete),
          ),
        );
        expect(
          state.canExecuteWrites,
          complete && origin != DataOrigin.persisted,
          reason: '$origin，完整度 $complete',
        );
      }
    }
    expect(empty.canExecuteWrites, isFalse);
    expect(fresh.copyWith(stale: true).canExecuteWrites, isFalse);
    expect(fresh.copyWith(issue: issue).canExecuteWrites, isFalse);
    expect(
      fresh.copyWith(data: result.withPartialError(issue)).canExecuteWrites,
      isFalse,
    );
    for (final activity in SyncActivity.values.where(
      (a) => a != SyncActivity.idle,
    )) {
      expect(fresh.copyWith(activity: activity).canExecuteWrites, isFalse);
    }
  });

  test('擦除类型后仍使用槽位的泛型检查回填和读取，类型错误保留原数据', () async {
    final slot = ResourceSlot<ReadResult<int>>(
      staleTime: Duration.zero,
      backing: ResourceBacking.sqliteBacked,
    );
    addTearDown(slot.dispose);
    final ResourceSlot<dynamic> erased = slot;
    final result = ReadResult(data: 1, evidence: evidence());
    erased.seedUntyped(result, fallbackUpdatedAt: now, stale: false);
    expect(slot.value.updatedAt, now);
    erased.seedUntyped(
      result,
      fallbackUpdatedAt: now,
      stale: true,
      useEvidenceTimestamp: true,
    );
    expect(slot.value.stale, isFalse);
    erased.seedUntyped(
      result,
      fallbackUpdatedAt: now,
      stale: true,
      useEvidenceTimestamp: true,
      preserveNewer: false,
    );
    expect(slot.value.updatedAt, fetchedAt);
    const wrong = ReadResult(data: '错误类型');
    expect(
      () => erased.seedUntyped(wrong, fallbackUpdatedAt: now, stale: false),
      throwsA(isA<TypeError>()),
    );
    await erased.loadUntyped(
      fetcher: (_) async => wrong,
      userInitiated: true,
      now: () => now,
    );
    expect(slot.value.issue, isNotNull);
    expect(slot.value.data, same(result));
    expect(slot.value.stale, isTrue);

    final next = ReadResult(data: 2, evidence: evidence());
    await erased.loadUntyped(
      fetcher: (_) async => next,
      userInitiated: true,
      now: () => now,
    );
    expect(slot.value.data, same(next));
    expect(slot.value.updatedAt, fetchedAt);
    expect(slot.value.issue, isNull);
    await erased.loadUntyped(
      fetcher: (_) async => const ReadResult(data: 3),
      userInitiated: true,
      now: () => now,
    );
    expect(slot.value.updatedAt, now);
  });

  test('缓存时间来自读取证据，校区日期跨天即过期', () {
    final result = ReadResult(
      data: 1,
      evidence: evidence(scopeDate: '2026-09-20'),
    );
    expect(cachedCoreSlotTimestamp(result), fetchedAt);
    expect(isScopeDateStale(result, now), isTrue);
    expect(
      isScopeDateStale(ReadResult(data: 1, evidence: evidence()), now),
      isFalse,
    );
  });

  test('渐进回填只隐去未完成批次的部分错误，保留在途状态和最终更新提示', () async {
    const key = JudgeSummariesKey(includeExpired: true);
    final client = FakeBridgeSessionClient();
    final store = ResourceStore(client: client, now: () => now);
    addTearDown(store.dispose);
    final slot = store.dynamicSlot<ReadResult<int>>(key);
    final gate = Completer<Object?>();
    client.onFetchDynamicSlot = (_, _, _) => gate.future;
    UiError? update;
    store.onUpdateRequired = (error) => update = error;
    final pending = store.refreshDynamicSlot<ReadResult<int>>(
      key,
      forceRefresh: true,
    );
    final partial = ReadResult(
      data: 1,
      evidence: evidence(complete: false),
      partialError: issue,
    );
    client.localDynamicData[key] = partial;
    await store.onResourceUpdated('judge', mutationSeq: 2, batchFinal: false);
    expect(slot.value.data!.data, 1);
    expect(slot.value.data!.partialError, isNull);
    expect(slot.value.updatedAt, fetchedAt);
    expect(slot.value.isBusy, isTrue);
    expect(slot.value.stale, isTrue);
    final complete = ReadResult(
      data: 2,
      evidence: evidence(),
      partialError: issue,
    );
    client.localDynamicData[key] = complete;
    await store.onResourceUpdated('judge', mutationSeq: 3, batchFinal: false);
    expect(slot.value.data, same(complete));
    gate.complete(complete);
    await pending;
    expect(slot.value.isBusy, isFalse);
    expect(update?.code, UbaaErrorCode.updateRequired);
    client.localDynamicData[key] = partial;
    await store.onResourceUpdated('judge', mutationSeq: 4, batchFinal: true);
    expect(slot.value.data, same(partial));
    expect(store.lastSeenMutationSeq, 4);
  });

  test('借阅动态槽位默认返回空借阅列表', () async {
    final store = ResourceStore(client: FakeBridgeSessionClient());
    addTearDown(store.dispose);
    const key = LibraryLoansKey();
    await store.refreshDynamicSlot<ReadResult<LibraryLoans>>(key);
    final state = store.dynamicSlot<ReadResult<LibraryLoans>>(key).value;
    expect(state.issue, isNull);
    expect(state.data?.data.entries, isEmpty);
    expect(state.data?.data.total, 0);
  });
}
