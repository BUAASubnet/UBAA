import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

final class _Agenda implements AgendaBackend {
  @override
  Future<void> openAccount(String accountId) async {}
  @override
  Future<void> deactivate() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _Client extends FakeBridgeSessionClient {
  _Client() {
    fakeAgendaBackend = _Agenda();
  }
  AgendaFailure? failure = AgendaFailure.inactive;
  int projections = 0;
  Completer<HomeTodoProjection>? delayed;

  @override
  Future<HomeTodoProjection> projectHomeTodos({
    required HomeTodoRequest request,
  }) async {
    projections++;
    if (delayed case final pending?) return pending.future;
    return HomeTodoProjection(const [], overlayFailure: failure);
  }
}

final _cached = HomeTodo(
  id: 'spoc:old',
  feature: FeatureId.spoc,
  title: '缓存作业',
  subtitle: 'SPOC',
  statusLabel: '未提交',
  timeLabel: '今天截止',
  sortTime: DateTime.utc(2026, 12, 8),
);

Future<void> _opened(ResourceStore store, _Client client) async {
  final service = AgendaService(client.agendaBackend!);
  addTearDown(service.dispose);
  await service.openAccount('fixture-user');
  client.failure = null;
  store.agendaService = service;
  await store.recomputeHomeTodosLocal();
}

void main() {
  for (final restart in [false, true]) {
    test('日程打开前其他首页来源照常完成，不误报或提前确认空待办，重启=$restart', () async {
      final client = _Client();
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      store.setAccountScope(
        const AccountScope(
          academic: StudentKind.undergraduate,
          detectedCampus: CampusArea.beijing,
        ),
      );
      store.seedFromBootstrap(
        sampleBootstrapData(homeTodos: [if (restart) _cached]),
      );
      final issues = <UiError>[];
      store.homeTodos.addListener(() {
        if (store.homeTodos.value.issue case final issue?) issues.add(issue);
      });
      await store.revalidateHomeOnStartup();
      expect(
        client.fetchedCoreSlots,
        containsAll([CoreSlotId.scheduleToday, CoreSlotId.spocAssignments]),
      );
      expect(issues, isEmpty);
      expect(store.homeTodos.value.data, restart ? [_cached] : null);
      expect(
        store.homeTodosReadiness.value,
        restart ? HomeTodosReadiness.cached : HomeTodosReadiness.waiting,
      );
      expect(client.projections, 0);
      await _opened(store, client);
      expect(client.projections, 1);
      expect(store.homeTodos.value.data, isEmpty);
      expect(store.homeTodosReadiness.value, HomeTodosReadiness.settled);
    });
  }

  test('日程打开失败时保留旧缓存，成功重开后再投影，已打开后失效仍报错', () async {
    final client = _Client();
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    store.seedFromBootstrap(sampleBootstrapData(homeTodos: [_cached]));
    store.agendaService = null;
    await store.recomputeHomeTodosLocal();
    expect(store.homeTodos.value.issue?.retryable, isTrue);
    expect(store.homeTodos.value.data, [_cached]);
    await _opened(store, client);
    expect(store.homeTodos.value.issue, isNull);
    expect(store.homeTodos.value.data, isEmpty);
    client.failure = AgendaFailure.inactive;
    await store.recomputeHomeTodosLocal();
    expect(store.homeTodos.value.issue?.retryable, isTrue);
  });

  test('日程未就绪不抹去引导失败或学校来源错误', () async {
    final client = _Client();
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    store.seedFromBootstrap(
      const BootstrapData(
        homeTodos: [],
        homeOverlayFailure: AgendaFailure.corrupt,
        mutationSeq: 1,
        accountEpoch: 1,
      ),
    );
    final issue = store.homeTodos.value.issue;
    expect(issue, isNotNull);
    await store.recomputeHomeTodosLocal();
    expect(store.homeTodos.value.issue, same(issue));
    store.clearBusinessSlots();
    store.spocAssignments.recordFailure(
      const UiError(
        code: UbaaErrorCode.networkError,
        title: '读取失败',
        message: '请重试',
      ),
    );
    await store.recomputeHomeTodosLocal();
    expect(store.homeTodosReadiness.value, HomeTodosReadiness.failed);
    expect(store.spocAssignments.value.issue?.code, UbaaErrorCode.networkError);
    expect(store.homeTodos.value.issue, isNull);
  });

  test('清理业务缓存保留本账号日程就绪状态', () async {
    final client = _Client();
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    await _opened(store, client);
    final agenda = store.agendaService;
    store.clearBusinessSlots();
    await store.recomputeHomeTodosLocal();
    expect(store.agendaService, same(agenda));
    expect(client.projections, 2);
    expect(store.homeTodos.value.data, isEmpty);
  });

  test('切号后不沿用上个账号的日程就绪状态或迟到投影', () async {
    final a = _Client();
    final store = ResourceStore(client: a);
    addTearDown(store.dispose);
    await _opened(store, a);
    final delayed = Completer<HomeTodoProjection>();
    a.delayed = delayed;
    final pending = store.recomputeHomeTodosLocal();
    expect(a.projections, 2);
    final b = _Client();
    store.resetAll();
    store.attachClient(b, accountId: 'next');
    delayed.complete(HomeTodoProjection([_cached]));
    await pending;
    await store.recomputeHomeTodosLocal();
    expect(store.agendaService, isNull);
    expect(store.homeTodos.value.hasData, isFalse);
    expect(store.homeTodos.value.issue, isNull);
    expect(store.homeTodosReadiness.value, HomeTodosReadiness.waiting);
  });
}
