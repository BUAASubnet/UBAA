import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/src/store/resource_store_helpers.dart'
    show kHomeTodoSourceSlots;
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/src/session_bindings.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

const _confirmedScope = AccountScope(
  academic: StudentKind.undergraduate,
  detectedCampus: CampusArea.beijing,
);

void main() {
  testWidgets('冷启动待办来源失败后显示重试，网络恢复后只在各来源明确返回空结果时显示空态', (tester) async {
    final network = StreamController<bool>.broadcast();
    addTearDown(network.close);
    final firstExam = Completer<void>();
    var failNetwork = true;
    var observed = false;
    final client = FakeBridgeSessionClient(scope: _confirmedScope)
      ..onProjectHomeTodos = ((_) async => const <HomeTodo>[])
      ..savedSession = true
      ..onFetchCoreSlot = (id, forceRefresh, cancellation) async {
        if (failNetwork) {
          if (id == CoreSlotId.exams) await firstExam.future;
          throw const BackendException(UbaaErrorCode.networkError);
        }
        return observed && kHomeTodoSourceSlots.contains(id)
            ? const FeatureResult.empty()
            : null;
      };
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          accountClientFactory: (_, _) => client,
          bootstrapByAccount: {
            'fixture-user': sampleBootstrapData(mutationSeq: 0),
          },
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'id',
            username: 'fixture-user',
          ),
        ),
        networkChanges: network.stream,
      ),
    );
    await tester.pump();
    final skeleton = find.byKey(const ValueKey('home-todos-skeleton'));
    final empty = find.byKey(const ValueKey('home-todos-empty'));
    final failed = find.byKey(const ValueKey('home-todos-failed'));
    expect(client.fetchedCoreSlots, contains(CoreSlotId.exams));
    expect(skeleton, findsOneWidget);
    expect(empty, findsNothing);

    firstExam.complete();
    await tester.pumpAndSettle();
    expect(failed, findsOneWidget);
    expect(
      find.descendant(of: failed, matching: find.text('重试')),
      findsOneWidget,
    );

    network.add(false);
    await tester.pumpAndSettle();
    failNetwork = false;
    network.add(true);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    final home = shell.home.homeStateListenable!.value;
    expect(client.networkChangedCalls, contains(true));
    expect(home.sources[FeatureId.exam]?.status, FeatureLoadStatus.idle);
    expect(home.projected, isFalse);
    expect(empty, findsNothing);
    observed = true;
    await shell.home.onRefreshHome!();
    await tester.pumpAndSettle();
    expect(home.busy, isFalse);
    expect(skeleton, findsNothing);
    expect(failed, findsNothing);
    expect(empty, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('无缓存启动和清缓存后的本地空投影保持未完成', () async {
    final client = FakeBridgeSessionClient(scope: _confirmedScope)
      ..onFetchCoreSlot = (id, force, cancellation) async {
        return kHomeTodoSourceSlots.contains(id)
            ? const FeatureResult.empty()
            : null;
      }
      ..onProjectHomeTodos = (_) async => [];
    final session = AppSession(
      configDir: '/tmp/ubaa-todos-projection',
      bridge: FakeBridgeAdapter(
        accountClientFactory: (_, _) => client,
        bootstrapByAccount: {
          'fixture-user': sampleBootstrapData(mutationSeq: 0),
        },
      ),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final bindings = HostSessionBindings(session: session);
    addTearDown(bindings.dispose);
    for (var pass = 0; pass < 2; pass++) {
      await session.store.recomputeHomeTodosLocal();
      expect(bindings.homeState.value.projected, isFalse);
      expect(
        bindings.homeState.value.sources[FeatureId.exam]?.status,
        FeatureLoadStatus.idle,
      );
      await bindings.refreshHome();
      expect(bindings.homeState.value.projected, isTrue);
      if (pass == 0) await session.current.clearBusinessCache();
    }
  });

  test('离开动态页后清缓存保持查询，主动重试重新监听原动态槽', () async {
    final client = FakeBridgeSessionClient();
    final session = AppSession(
      configDir: '/tmp/ubaa-feature-exit',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: MemoryLocalAccountStore(
        initialAccount: const LocalAccount(id: 'id', username: 'fixture-user'),
      ),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    final bindings = HostSessionBindings(session: session);
    addTearDown(bindings.dispose);
    const key = ExamArrangementKey('合成学期');
    const query = FeatureQuery(term: '合成学期');
    await bindings.onFeatureQuery(FeatureId.exam, query);
    final snapshots = bindings.snapshotListenables[FeatureId.exam]!;
    bindings.onExitFeature(FeatureId.exam);
    await session.current.clearBusinessCache();
    final cleared = session.store.dynamicSlot<FeatureResult>(key);
    expect(cleared.isVisible, isFalse);
    expect(snapshots.value.readContext?.hasSameQuery(query), isTrue);
    bindings.onEnterFeature(FeatureId.exam);
    await bindings.onRetryFeature(FeatureId.exam);
    expect(cleared.isVisible, isTrue);
    expect(client.fetchedDynamicSlots.last, key);
    expect(snapshots.value.status, isNot(FeatureLoadStatus.idle));
  });

  testWidgets('启动快照没有待办记录时等待考试结果，完整核对后才显示空态', (tester) async {
    final pause = AsyncPause();
    final client =
        FakeBridgeSessionClient(
            accountId: 'empty-todo-user',
            scope: _confirmedScope,
          )
          ..onProjectHomeTodos = ((_) async => const <HomeTodo>[])
          ..savedSession = true
          ..corePauseFor = ((id) => id == CoreSlotId.exams ? pause : null);
    final adapter = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
      bootstrapByAccount: <String, BootstrapData>{
        'empty-todo-user': sampleBootstrapData(
          accountId: 'empty-todo-user',
          homeTodos: const <HomeTodo>[],
        ),
      },
    );
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(
        id: 'id-e',
        username: 'empty-todo-user',
      ),
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: adapter,
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
      ),
    );
    await tester.pump();
    expect(client.fetchedCoreSlots, contains(CoreSlotId.exams));
    expect(find.byKey(const ValueKey('home-todos-skeleton')), findsOneWidget);
    expect(find.text('当前没有待办'), findsNothing);

    pause.release();
    await tester.pumpAndSettle();
    expect(find.byType(UbaaMainShell), findsOneWidget);
    expect(find.byKey(const ValueKey('home-todos-skeleton')), findsNothing);
    expect(find.text('当前没有待办'), findsOneWidget);
  });

  test('启动重验后 3 分钟内触发前台恢复不得重复刷新未过期的首页或惰性槽位', () async {
    var now = DateTime.utc(2026, 9, 21, 8, 0);
    final client = FakeBridgeSessionClient(accountId: 'fg-user');
    final adapter = FakeBridgeAdapter(accountClientFactory: (_, _) => client);
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(id: 'id-fg', username: 'fg-user'),
    );
    final session = AppSession(
      configDir: '/tmp/ubaa-fg-3m',
      bridge: adapter,
      localAccountStore: accounts,
      now: () => now,
    );
    addTearDown(session.dispose);

    await session.bootstrap(triggerStartupRevalidation: true);
    final bindings = HostSessionBindings(session: session, now: () => now);
    addTearDown(bindings.dispose);
    void noop() {}
    bindings.homeState.addListener(noop);
    addTearDown(() => bindings.homeState.removeListener(noop));

    await Future<void>.delayed(Duration.zero);
    client.fetchedCoreSlots.clear();

    now = now.add(const Duration(minutes: 1));
    await session.onForegroundResumed();

    expect(client.fetchedCoreSlots, isEmpty);
  });
}
