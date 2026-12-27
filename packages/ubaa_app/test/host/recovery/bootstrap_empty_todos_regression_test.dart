import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/src/store/resource_store_helpers.dart'
    show kHomeTodoSourceSlots;
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/host/session_bindings.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../support/host_harness.dart';

const _confirmedScope = AccountScope(
  academic: StudentKind.undergraduate,
  detectedCampus: CampusArea.beijing,
  campusPreference: CampusPreference.auto,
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
      ..savedSession = true;
    client.onFetchCoreSlot = (id, forceRefresh, cancellation) async {
      if (failNetwork) {
        if (id == CoreSlotId.exams) await firstExam.future;
        throw const BackendException(UbaaErrorCode.networkError);
      }
      return observed && kHomeTodoSourceSlots.contains(id)
          ? client.defaultCoreValue(id)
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
    final home = shell.host.homeStateListenable!.value;
    expect(client.networkChangedCalls, contains(true));
    expect(home.exams?.hasData ?? false, isFalse);
    expect(home.exams?.isBusy ?? false, isFalse);
    expect(home.projected, isFalse);
    expect(empty, findsNothing);
    observed = true;
    await shell.host.onRefreshHome!();
    await tester.pumpAndSettle();
    expect(home.busy, isFalse);
    expect(skeleton, findsNothing);
    expect(failed, findsNothing);
    expect(empty, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('无缓存启动和清缓存后的本地空投影保持未完成', () async {
    final client = FakeBridgeSessionClient(scope: _confirmedScope)
      ..onProjectHomeTodos = (_) async => [];
    client.onFetchCoreSlot = (id, force, cancellation) async {
      return kHomeTodoSourceSlots.contains(id)
          ? client.defaultCoreValue(id)
          : null;
    };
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
      expect(bindings.homeState.value.exams?.hasData ?? false, isFalse);
      expect(bindings.homeState.value.exams?.isBusy ?? false, isFalse);
      await bindings.refreshHome();
      expect(bindings.homeState.value.projected, isTrue);
      if (pass == 0) await session.current.clearBusinessCache();
    }
  });

  test('离开动态页后清缓存保持不可见，重新进入并刷新时重拉原动态槽', () async {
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
    const key = ScheduleWeeksKey('合成学期');
    final slot = session.store.dynamicSlot<ReadResult<List<Week>>>(key);
    final releaseFirst = slot.retainVisibility();
    await session.store.refreshDynamicSlot<ReadResult<List<Week>>>(
      key,
      userInitiated: true,
      forceRefresh: true,
    );
    expect(client.fetchedDynamicSlots.last, key);

    releaseFirst();
    await session.current.clearBusinessCache();
    final cleared = session.store.dynamicSlot<ReadResult<List<Week>>>(key);
    expect(cleared.isVisible, isFalse);
    expect(cleared.value.hasData, isFalse);

    final releaseSecond = cleared.retainVisibility();
    addTearDown(releaseSecond);
    await session.store.refreshDynamicSlot<ReadResult<List<Week>>>(
      key,
      userInitiated: true,
      forceRefresh: true,
    );
    expect(cleared.isVisible, isTrue);
    expect(client.fetchedDynamicSlots.last, key);
    expect(cleared.value.hasData, isTrue);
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

  testWidgets('启动快照已完整观测全部适用待办来源且为空时，首帧直出空态不闪骨架条', (tester) async {
    final pause = AsyncPause();
    final client =
        FakeBridgeSessionClient(
            accountId: 'cached-empty-user',
            scope: _confirmedScope,
          )
          ..onProjectHomeTodos = ((_) async => const <HomeTodo>[])
          ..savedSession = true
          ..corePauseFor = ((id) => id == CoreSlotId.exams ? pause : null);
    final observedSources = [
      for (final feature in const [
        AgendaFeature.bykc,
        AgendaFeature.spoc,
        AgendaFeature.judge,
        AgendaFeature.cgyy,
        AgendaFeature.signin,
        AgendaFeature.exam,
        AgendaFeature.ygdk,
      ])
        AgendaSource(
          feature: feature,
          observations: [
            AgendaObservation(
              scope: AgendaCacheScope(
                route: ConnectionMode.direct,
                kind: AgendaCacheKind.spocSelection,
              ),
              fetchedAt: 1790000000,
              lastVerifiedAt: 1790000000,
              lastAttemptAt: 1790000000,
              lastAttemptSucceeded: true,
              completeness: AgendaCompleteness.complete,
            ),
          ],
          missingScopes: const [],
          unprojectableCount: 0,
        ),
    ];
    final base = sampleBootstrapData(
      accountId: 'cached-empty-user',
      homeTodos: const <HomeTodo>[],
    );
    final adapter = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
      bootstrapByAccount: <String, BootstrapData>{
        'cached-empty-user': BootstrapData(
          todaySchedule: base.todaySchedule,
          weekSchedule: base.weekSchedule,
          currentWeek: const Week(
            serialNumber: 10,
            name: '第10周',
            startDate: '2026-11-02',
            endDate: '2026-11-08',
            curWeek: true,
            term: '2026-2027-1',
          ),
          homeTodos: const <HomeTodo>[],
          homeSources: observedSources,
          maskedProfile: base.maskedProfile,
          displayProfile: base.displayProfile,
          campusProfile: base.campusProfile,
          mutationSeq: base.mutationSeq,
          accountEpoch: base.accountEpoch,
          fetchedAt: base.fetchedAt,
        ),
      },
    );
    final accounts = MemoryLocalAccountStore(
      initialAccount: const LocalAccount(
        id: 'id-ce',
        username: 'cached-empty-user',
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
    expect(find.byType(UbaaMainShell), findsOneWidget);
    expect(find.byKey(const ValueKey('home-todos-skeleton')), findsNothing);
    expect(find.text('当前没有待办'), findsOneWidget);

    pause.release();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('home-todos-skeleton')), findsNothing);
    expect(find.text('当前没有待办'), findsOneWidget);
  });
}
