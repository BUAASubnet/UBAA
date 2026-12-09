import 'dart:async';
import 'package:test/test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

final now = AgendaTime(
  rfc3339: '2026-03-01T00:00:00+08:00',
  timezone: 'Asia/Shanghai',
);
const unknown = AgendaSyncReport(
  status: AgendaSyncStatus.outcomeUnknown,
  pendingCount: 1,
  changedCount: 0,
);
void main() {
  test('同步成功后迟到的旧待同步计数不能覆盖新结果', () async {
    final backend = Backend()
      ..enabled = true
      ..result = const AgendaSyncReport(
        status: AgendaSyncStatus.upToDate,
        pendingCount: 0,
        changedCount: 0,
      );
    final service = AgendaService(backend);
    await service.openAccount('same-account');
    backend.countGate = Completer<int>();
    await service.complete('item', null, true, now);
    await Future<void>.delayed(Duration.zero);
    expect(service.syncState.localPendingCount, 0);
    backend.countGate!.complete(1);
    await Future<void>.delayed(Duration.zero);
    expect(service.syncState.localPendingCount, 0);
    await service.dispose();
  });

  test('自动同步失败仍更新本机待同步数量', () async {
    final backend = Backend()
      ..enabled = true
      ..result = const AgendaSyncReport(
        status: AgendaSyncStatus.upToDate,
        pendingCount: 0,
        changedCount: 0,
      );
    final service = AgendaService(backend);
    await service.openAccount('same-account');
    await service.sync(AgendaSyncAction.pull, now);
    backend.failure = StateError('合成网络失败');
    await service.complete('item', null, true, now);
    await Future<void>.delayed(Duration.zero);
    expect(service.syncState.error, same(backend.failure));
    expect(service.syncState.localPendingCount, 1);
    expect(backend.calls, [AgendaSyncAction.pull, AgendaSyncAction.push]);
    await service.dispose();
  });

  test('准备和取消启用作业不保存许可，确认执行后才允许后续自动同步', () async {
    final backend = Backend();
    final service = AgendaService(backend);
    await service.openAccount('same-account');
    service.prepareSync(AgendaSyncAction.createConfirmed, now);
    expect(backend.enabled, isFalse);
    expect(service.syncEnabled, isFalse);
    expect(backend.calls, isEmpty);
    await service.sync(AgendaSyncAction.push, now);
    expect(service.syncEnabled, isFalse);
    await service.sync(AgendaSyncAction.createConfirmed, now);
    expect(service.syncEnabled, isTrue);
    await service.complete('item', null, true, now);
    await Future<void>.delayed(Duration.zero);
    expect(backend.calls, [
      AgendaSyncAction.push,
      AgendaSyncAction.createConfirmed,
      AgendaSyncAction.push,
    ]);
    await service.dispose();
  });
  test('未启用同步时本机保存不准备云端作业', () async {
    final backend = Backend();
    final service = AgendaService(backend);
    await service.openAccount('same-account');
    try {
      await service.complete('item', null, true, now);
      await Future<void>.delayed(Duration.zero);
      expect(backend.localWrites, 1);
      expect(backend.calls, isEmpty);
    } finally {
      await service.dispose();
    }
  });
  test('显式只读拉取不启用本机保存后的自动同步', () async {
    final backend = Backend();
    final service = AgendaService(backend);
    await service.openAccount('same-account');
    try {
      await service.sync(AgendaSyncAction.pull, now);
      await service.complete('item', null, true, now);
      await Future<void>.delayed(Duration.zero);
      expect(backend.localWrites, 1);
      expect(backend.calls, [AgendaSyncAction.pull]);
    } finally {
      await service.dispose();
    }
  });
  test('本机修改触发一次上传，unknown 保留状态且不自行重试', () async {
    final backend = Backend()..enabled = true;
    final service = AgendaService(backend);
    await service.openAccount('same-account');
    await service.complete('item', null, true, now);
    await Future<void>.delayed(Duration.zero);
    expect(backend.calls, [AgendaSyncAction.push]);
    expect(service.syncState.report?.status, AgendaSyncStatus.outcomeUnknown);
    expect(service.syncState.report?.pendingCount, 1);
    await Future<void>.delayed(Duration.zero);
    expect(backend.calls, [AgendaSyncAction.push]);
    await service.dispose();
  });
  test('拉取等待不阻止本机保存，同账号重新打开拒绝旧同步结果', () async {
    final backend = Backend()..gate = Completer<AgendaSyncReport>();
    final service = AgendaService(backend);
    await service.openAccount('same-account');
    final pulling = service.sync(AgendaSyncAction.pull, now);
    final rejected = expectLater(
      pulling,
      throwsA(
        isA<AgendaException>().having(
          (e) => e.failure,
          '类别',
          AgendaFailure.superseded,
        ),
      ),
    );
    await backend.started.future;
    await service.complete('item', null, true, now);
    expect(backend.localWrites, 1);
    await service.close();
    await service.openAccount('same-account');
    backend.gate!.complete(unknown);
    await rejected;
    await Future<void>.delayed(Duration.zero);
    expect(backend.calls, [AgendaSyncAction.pull]);
    expect(service.syncState.report, isNull);
    expect(service.syncState.error, isNull);
    await service.dispose();
  });
  test('显式同步失败保留原错误且不自行发起后续作业', () async {
    final failure = StateError('合成网络失败');
    final backend = Backend()..failure = failure;
    final service = AgendaService(backend);
    await service.openAccount('same-account');
    await expectLater(
      service.sync(AgendaSyncAction.push, now),
      throwsA(same(failure)),
    );
    expect(service.syncState.error, same(failure));
    await Future<void>.delayed(Duration.zero);
    expect(backend.calls, [AgendaSyncAction.push]);
    await service.dispose();
  });
  test('确认同步失败后读取许可失败仍交付原同步错误', () async {
    final failure = StateError('合成上传失败');
    final backend = Backend();
    final service = AgendaService(backend);
    await service.openAccount('same-account');
    backend.failure = failure;
    backend.preferenceFailure = StateError('合成本机读取失败');
    await expectLater(
      service.sync(AgendaSyncAction.createConfirmed, now),
      throwsA(same(failure)),
    );
    expect(service.syncState.error, same(failure));
    expect(backend.calls, [AgendaSyncAction.createConfirmed]);
    await service.dispose();
  });
  test('清除本机资料不触发云端上传', () async {
    final backend = Backend();
    final service = AgendaService(backend);
    await service.openAccount('same-account');
    await service.clearLocalData();
    await Future<void>.delayed(Duration.zero);
    expect(backend.calls, isEmpty);
    await service.dispose();
  });

  test('防抖将短时间多次本机写入合并为一次后台同步', () async {
    final backend = Backend()
      ..enabled = true
      ..result = const AgendaSyncReport(
        status: AgendaSyncStatus.upToDate,
        pendingCount: 0,
        changedCount: 0,
      );
    final service = AgendaService(
      backend,
      syncDebounce: const Duration(milliseconds: 40),
    );
    await service.openAccount('same-account');
    await service.complete('a', null, true, now);
    await service.complete('b', null, true, now);
    await service.complete('c', null, true, now);
    expect(backend.calls, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(backend.calls, [AgendaSyncAction.push]);
    await service.dispose();
  });

  test('clearLocalData 取消挂起防抖计时器并不再触发旧推送', () async {
    final backend = Backend()
      ..enabled = true
      ..result = const AgendaSyncReport(
        status: AgendaSyncStatus.upToDate,
        pendingCount: 0,
        changedCount: 0,
      );
    final service = AgendaService(
      backend,
      syncDebounce: const Duration(milliseconds: 30),
    );
    await service.openAccount('same-account');
    await service.complete('a', null, true, now);
    await service.clearLocalData();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(backend.calls, isEmpty);
    await service.dispose();
  });

  test('在途同步期间的多次写入合并为最多一次后续同步且手动同步取消挂起防抖', () async {
    final backend = Backend()
      ..enabled = true
      ..gate = Completer<AgendaSyncReport>();
    final service = AgendaService(
      backend,
      syncDebounce: const Duration(milliseconds: 20),
    );
    await service.openAccount('same-account');
    final first = service.sync(AgendaSyncAction.push, now);
    await backend.started.future;
    final noDebounceService = AgendaService(backend);
    // 同服务在途期间连续触发三次立即写入：应只排入一次后续 push。
    await service.dispose();
    final coalescedBackend = Backend()
      ..enabled = true
      ..gate = Completer<AgendaSyncReport>();
    final coalesced = AgendaService(coalescedBackend);
    await coalesced.openAccount('same-account');
    final active = coalesced.sync(AgendaSyncAction.push, now);
    await coalescedBackend.started.future;
    await coalesced.complete('a', null, true, now);
    await coalesced.complete('b', null, true, now);
    await coalesced.complete('c', null, true, now);
    coalescedBackend.gate!.complete(
      const AgendaSyncReport(
        status: AgendaSyncStatus.upToDate,
        pendingCount: 0,
        changedCount: 0,
      ),
    );
    await active;
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(coalescedBackend.calls, [
      AgendaSyncAction.push,
      AgendaSyncAction.push,
    ]);
    await coalesced.dispose();
    expect(first, isA<Future<AgendaSyncReport>>());
    await noDebounceService.dispose();
  });

  test('关闭账号取消挂起防抖', () async {
    final backend = Backend()..enabled = true;
    final service = AgendaService(
      backend,
      syncDebounce: const Duration(milliseconds: 30),
    );
    await service.openAccount('same-account');
    await service.complete('a', null, true, now);
    await service.close();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(backend.calls, isEmpty);
    await service.dispose();
  });

  test('认证失败触发一次恢复并重做确认准备，恢复失败或非认证失败不再重试', () async {
    final backend = Backend();
    final service = AgendaService(backend);
    await service.openAccount('same-account');
    var recoveries = 0;
    var clearFailureOnRecover = true;
    final phases = <AgendaSyncPhase?>[];
    final sub = service.syncUpdates.listen((s) => phases.add(s.phase));
    service.onRecoverAuth = (error, action, onStart) async {
      recoveries++;
      onStart();
      if (clearFailureOnRecover) {
        backend.failure = null;
      }
      return true;
    };
    backend.failure = StateError('auth needed');
    final report = await service.sync(AgendaSyncAction.createConfirmed, now);
    expect(report.status, AgendaSyncStatus.outcomeUnknown);
    expect(recoveries, 1);
    expect(backend.calls, [
      AgendaSyncAction.createConfirmed,
      AgendaSyncAction.createConfirmed,
    ]);
    expect(phases, contains(AgendaSyncPhase.recovering));

    // 即使恢复后依然失败，也不应循环恢复。
    clearFailureOnRecover = false;
    backend.failure = StateError('still failing');
    await expectLater(
      service.sync(AgendaSyncAction.pull, now),
      throwsStateError,
    );
    expect(recoveries, 2);
    expect(
      backend.calls.where((c) => c == AgendaSyncAction.pull),
      hasLength(2),
    );

    await sub.cancel();
    await service.dispose();
  });
}

class Backend implements AgendaBackend, AgendaSyncBackend {
  AgendaSyncReport result = unknown;
  bool enabled = false;
  @override
  Future<bool> syncEnabled() async {
    if (preferenceFailure != null) throw preferenceFailure!;
    return enabled;
  }

  final calls = <AgendaSyncAction>[];
  final started = Completer<void>();
  Completer<AgendaSyncReport>? gate;
  Object? failure;
  Object? preferenceFailure;
  int localWrites = 0;
  Completer<int>? countGate;
  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<void> deactivate() async {}
  @override
  Future<void> complete(
    String itemId,
    AgendaTime? at,
    bool completed,
    AgendaTime now,
  ) async {
    localWrites++;
  }

  @override
  Future<int> clearLocalData() async => 0;
  @override
  Future<int> unsyncedCount() async => countGate?.future ?? localWrites;
  @override
  AgendaSyncJob prepareSync(AgendaSyncAction action, AgendaTime now) =>
      () => sync(action, now);

  Future<AgendaSyncReport> sync(AgendaSyncAction action, AgendaTime now) async {
    if (action == AgendaSyncAction.createConfirmed) enabled = true;
    calls.add(action);
    if (!started.isCompleted) started.complete();
    if (failure != null) throw failure!;
    return gate?.future ?? result;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
