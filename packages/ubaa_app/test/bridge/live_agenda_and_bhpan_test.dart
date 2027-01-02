import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/bridge/agenda/live_agenda_backend.dart';
import 'package:ubaa_app/src/bridge/features/bhpan_cloud_print.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show AgendaSyncPhase, AgendaSyncStatus;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    hide AgendaSyncAction, AgendaSyncPhase, AgendaSyncStatus;
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  test('LiveAgendaBackend 使用 subscribePhase 事件流替代轮询并透传新控制方法', () async {
    final fakeClient = _FakeBridgeClient();
    final fakeStore = _FakeBridgeAgendaStore();
    final fakeSync = _FakeBridgeAgendaSyncService();
    final backend = LiveAgendaBackend(
      configDir: '/tmp/ubaa-test',
      client: () => fakeClient,
      openAgendaStore: ({required configDir, required accountId}) async =>
          fakeStore,
      openSyncService: ({required agenda}) async => fakeSync,
    );

    await backend.openAccount('acc-1');
    expect(await backend.lastSyncedAt(), 123456);
    await backend.disableSync();
    expect(fakeStore.disableSyncCalls, 1);

    final phases = <AgendaSyncPhase>[];
    final job = backend.prepareSyncWithProgress(
      AgendaSyncAction.pull,
      AgendaTime(
        rfc3339: '2026-03-01T00:00:00+08:00',
        timezone: 'Asia/Shanghai',
      ),
      onPhase: phases.add,
    );
    final future = job();
    await Future<void>.delayed(Duration.zero);
    fakeSync.emit(rust.AgendaSyncPhase.locating);
    fakeSync.emit(rust.AgendaSyncPhase.downloading);
    fakeSync.emit(rust.AgendaSyncPhase.idle);
    await Future<void>.delayed(Duration.zero);
    fakeClient.syncGate!.complete(
      const BridgeAgendaSyncReport(
        status: rust.AgendaSyncStatus.upToDate,
        pendingCount: 0,
        changedCount: 3,
        lastSyncedAt: 987654,
        strayCount: 2,
      ),
    );
    final report = await future;
    expect(report.lastSyncedAt, 987654);
    expect(report.strayCount, 2);
    expect(phases, [
      AgendaSyncPhase.connecting,
      AgendaSyncPhase.locating,
      AgendaSyncPhase.downloading,
    ]);
    expect(fakeSync.activeListeners, 0);

    final republish = await backend.prepareForceRepublish(
      AgendaTime(
        rfc3339: '2026-03-01T00:00:00+08:00',
        timezone: 'Asia/Shanghai',
      ),
    )();
    expect(republish.strayCount, 1);
    expect(fakeClient.forceRepublishCalls, 1);

    final discard = await backend.prepareDiscardClearedPending(
      AgendaTime(
        rfc3339: '2026-03-01T00:00:00+08:00',
        timezone: 'Asia/Shanghai',
      ),
    )();
    expect(discard.pendingCount, 0);
    expect(fakeClient.discardCalls, 1);

    backend.close();
  });

  test('LiveBhpanService 目录浏览默认 completeList 并透传全部 7.0.6.8 新接口', () async {
    final client = _FakeBridgeClient();
    final service = LiveBhpanService(client);
    await service.recoverAuth();
    expect(client.bhpanRecoverAuthCalls, 1);

    await service.read(const BhpanRead(BhpanReadView.directory, target: 'dir'));
    expect(client.lastBhpanQuery?.view, BridgeBhpanReadView.completeList);

    expect((await service.quota()).usedBytes, 50);
    expect((await service.docLibQuota('root')).allocatedBytes, 200);
    expect((await service.recycleRetention()).days, -1);
    expect((await service.recycleListPage(0, 100)).hasMore, isTrue);
    expect((await service.search('report')).totalHits, 1);
    expect((await service.fileRevisions('f1')).single.rev, 'rev-1');

    final transfer = LiveBhpanTransferTask(client, _FakeBridgeBhpanTransfer());
    await service.downloadRevision(
      fileHandle: 'f1',
      rev: 'rev-1',
      destPath: '/tmp/out',
      overwrite: true,
      transfer: transfer,
    );
    await service.uploadWithPolicy(
      parent: 'dir',
      path: '/tmp/in',
      name: 'a.txt',
      policy: BhpanDupPolicy.overwrite,
      transfer: transfer,
    );
    await service.restoreWithPolicy('rec-1', BhpanDupPolicy.rename);
    await service.restoreRevision('f1', 'rev-1');
    expect(
      client.lastBhpanWrite?.kind,
      BridgeBhpanMutationKind.restoreRevision,
    );
    transfer.dispose();
  });

  test(
    'AppSession.recoverAuthForAgendaSync 调用 bhpanRecoverAuth 而非 campusProfile',
    () async {
      final fakeBhpan = _RecordingBhpanService();
      final fakeClient = FakeBridgeSessionClient()
        ..fakeBhpanService = fakeBhpan;
      final session = AppSession(
        configDir: '/tmp/ubaa-recover',
        bridge: FakeBridgeAdapter(
          openClientFactory: () => fakeClient,
          accountClientFactory: (id, identity) => fakeClient,
        ),
      );
      addTearDown(session.dispose);

      await session.login(
        const LoginInput(username: '20260001', password: 'pw'),
        triggerStartupRevalidation: false,
      );
      final ok = await session.recoverAuthForAgendaSync();
      expect(ok, isTrue);
      expect(fakeBhpan.recoverCalls, 1);
    },
  );
}

final class _FakeBridgeAgendaStore implements BridgeAgendaStore {
  int disableSyncCalls = 0;

  @override
  Future<void> activate() async {}
  @override
  Future<void> deactivate() async {}
  @override
  Future<void> close() async {}
  @override
  void dispose() {}
  @override
  Future<void> disableSync() async => disableSyncCalls++;
  @override
  Future<int?> lastSyncedAt() async => 123456;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeBridgeAgendaSyncService implements BridgeAgendaSyncService {
  late final _controller = StreamController<rust.AgendaSyncPhase>.broadcast(
    onListen: () => activeListeners++,
    onCancel: () => activeListeners--,
  );
  int activeListeners = 0;

  void emit(rust.AgendaSyncPhase phase) => _controller.add(phase);

  @override
  Stream<rust.AgendaSyncPhase> subscribePhase() => _controller.stream;

  @override
  void dispose() {
    _controller.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeBridgeBhpanTransfer implements BridgeBhpanTransfer {
  @override
  void cancel() {}

  @override
  void dispose() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeBridgeClient implements BridgeClient {
  Completer<BridgeAgendaSyncReport>? syncGate;
  int forceRepublishCalls = 0;
  int discardCalls = 0;
  int bhpanRecoverAuthCalls = 0;
  BridgeBhpanQuery? lastBhpanQuery;
  BridgeBhpanWrite? lastBhpanWrite;

  @override
  Future<BridgeAgendaSyncReport> syncAgenda({
    required BridgeAgendaSyncService service,
    required dynamic action,
    required BridgeAgendaTime now,
  }) {
    syncGate = Completer<BridgeAgendaSyncReport>();
    return syncGate!.future;
  }

  @override
  Future<BridgeAgendaSyncReport> agendaSyncForceRepublish({
    required BridgeAgendaSyncService service,
    required BridgeAgendaTime now,
  }) async {
    forceRepublishCalls++;
    return const BridgeAgendaSyncReport(
      status: rust.AgendaSyncStatus.upToDate,
      pendingCount: 0,
      changedCount: 1,
      strayCount: 1,
    );
  }

  @override
  Future<BridgeAgendaSyncReport> agendaSyncDiscardClearedPending({
    required BridgeAgendaSyncService service,
    required BridgeAgendaTime now,
  }) async {
    discardCalls++;
    return const BridgeAgendaSyncReport(
      status: rust.AgendaSyncStatus.upToDate,
      pendingCount: 0,
      changedCount: 0,
    );
  }

  @override
  Future<void> bhpanRecoverAuth() async => bhpanRecoverAuthCalls++;

  @override
  Future<BhpanPage> bhpanRead({required BridgeBhpanQuery query}) async {
    lastBhpanQuery = query;
    return const BhpanPage(
      items: [],
      range: BhpanListRange.unknown,
      route: ConnectionMode.direct,
      fetchedAt: 1,
    );
  }

  @override
  Future<BridgeBhpanQuota> bhpanQuota() async =>
      const BridgeBhpanQuota(allocatedBytes: 100, usedBytes: 50);

  @override
  Future<BridgeBhpanQuota> bhpanDocLibQuota({
    required String rootHandle,
  }) async => const BridgeBhpanQuota(allocatedBytes: 200, usedBytes: 10);

  @override
  Future<BridgeBhpanRecycleRetention> bhpanRecycleRetention() async =>
      const BridgeBhpanRecycleRetention(adminControl: false, days: -1);

  @override
  Future<BridgeBhpanRecyclePage> bhpanRecycleListPage({
    required int start,
    required int limit,
  }) async => BridgeBhpanRecyclePage(
    items: const [],
    start: start,
    limit: limit,
    hasMore: true,
  );

  @override
  Future<BridgeBhpanSearchResult> bhpanSearch({
    required String keyword,
    String? scopeFolder,
    required int start,
    required int rows,
  }) async => const BridgeBhpanSearchResult(hits: [], totalHits: 1, next: 0);

  @override
  Future<List<BridgeBhpanFileRevision>> bhpanFileRevisions({
    required String fileHandle,
  }) async => const [
    BridgeBhpanFileRevision(
      rev: 'rev-1',
      name: 'a.txt',
      size: 10,
      modifiedAt: 1,
      editor: 'u',
    ),
  ];

  @override
  Future<BhpanDownloadReceipt> bhpanDownloadRevision({
    required String fileHandle,
    required String rev,
    required String destPath,
    required bool overwrite,
    required BridgeBhpanTransfer transfer,
  }) async => const BhpanDownloadReceipt(bytes: 10, batch: false);

  @override
  Future<BhpanWriteReceipt> bhpanUploadWithPolicy({
    required String parent,
    required String path,
    required String name,
    required BridgeBhpanDupPolicy policy,
    required BridgeBhpanTransfer transfer,
  }) async => const BhpanWriteReceipt();

  @override
  Future<BhpanWriteReceipt> bhpanWrite({
    required BridgeBhpanWrite request,
  }) async {
    lastBhpanWrite = request;
    return const BhpanWriteReceipt();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _RecordingBhpanService implements BhpanService {
  int recoverCalls = 0;

  @override
  Future<void> recoverAuth() async => recoverCalls++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
