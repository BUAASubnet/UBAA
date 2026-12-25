import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

final class _Agenda implements AgendaBackend {
  bool opened = false;
  @override
  Future<void> openAccount(String accountId) async => opened = true;
  @override
  Future<void> deactivate() async => opened = false;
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
  test('退出先拒绝日程操作，平台清理完成后再释放日程、槽位与客户端', () async {
    final client = _Client();
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final auth = session.current;
    final agenda = auth.agenda!;
    final backend = client.agendaBackend! as _Agenda;
    await agenda.openAccount(auth.account.id);
    var cleaned = false;
    auth.clearPlatformState = () async {
      expect(session.phase.value, AppPhase.signingOut);
      expect(client.logoutCalls, 1);
      expect(client.disposeCalls, 0);
      expect(auth.store.isDisposed, isFalse);
      expect(backend.opened, isTrue);
      await expectLater(
        agenda.openAccount(auth.account.id),
        throwsA(isA<AgendaException>()),
      );
      cleaned = true;
    };
    await session.logout();
    expect(cleaned, isTrue);
    expect(backend.opened, isFalse);
    expect(auth.store.isDisposed, isTrue);
    expect(client.disposeCalls, 1);
    expect(session.phase.value, AppPhase.login);
  });

  for (final restart in [false, true]) {
    test('日程打开前其他首页来源照常完成，不误报或提前确认空待办，重启=$restart', () async {
      final client = _Client();
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      store.setAccountScope(
        const AccountScope(
          campusPreference: CampusPreference.auto,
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
    expect(issue?.code, UbaaErrorCode.internalError);
    expect(issue?.kind, UbaaErrorKind.internal);
    expect(issue?.title, '日程数据损坏');
    expect(issue?.retryable, isFalse);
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
    store.dispose();
    final next = ResourceStore(client: b, accountId: 'next');
    addTearDown(next.dispose);
    delayed.complete(HomeTodoProjection([_cached]));
    await pending;
    await next.recomputeHomeTodosLocal();
    expect(next.agendaService, isNull);
    expect(next.homeTodos.value.hasData, isFalse);
    expect(next.homeTodos.value.issue, isNull);
    expect(next.homeTodosReadiness.value, HomeTodosReadiness.waiting);
  });
}
