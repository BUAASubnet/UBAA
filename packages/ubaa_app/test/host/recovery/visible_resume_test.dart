import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_test_support/lifecycle.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as fixtures;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('复网仅在学习页可见时重验失败的课程汇总来源', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final accounts = await fixtures.widgetAccounts(tester);
    final events = StreamController<bool>.broadcast();
    addTearDown(events.close);
    var requests = 0;
    final client = FakeBridgeSessionClient()
      ..savedSession = true
      ..onFetchCoreSlot = (id, _, _) async {
        if (id != CoreSlotId.spocCourses) return null;
        if (++requests < 3) throw StateError('合成读取失败');
        return const <SpocCourse>[];
      };
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: accounts,
        initialDestination: UiDestination.study,
        networkChanges: events.stream,
      ),
    );
    await accounts.settle(tester);
    Future<void> pumpTab() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    Future<void> reconnect() async {
      events.add(false);
      await tester.pump();
      events.add(true);
      await pumpTab();
    }

    await pumpTab();
    expect(requests, 1);
    await tester.tap(find.byKey(const ValueKey<String>('tab-首页')));
    await pumpTab();
    await reconnect();
    expect(requests, 1);

    await tester.tap(find.byKey(const ValueKey<String>('tab-学习')));
    await pumpTab();
    expect(requests, 2);
    await reconnect();
    expect(requests, 3);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('单槽位静默重验期间保留已有课程与待办且更新后平滑刷新', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final accounts = await fixtures.widgetAccounts(tester);
    final schedulePause = AsyncPause();
    final todosPause = AsyncPause();
    final client = FakeBridgeSessionClient()
      ..savedSession = true
      ..corePauseFor = (id) => switch (id) {
        CoreSlotId.scheduleToday => schedulePause,
        CoreSlotId.homeTodos => todosPause,
        _ => null,
      };
    client.remoteCoreData[CoreSlotId.scheduleToday] = FeatureResult.success(
      evidence: DataEvidence(
        accountId: 'fixture-user',
        origin: DataOrigin.online,
        fetchedAt: DateTime.now(),
        complete: true,
        savedForOffline: true,
        scopeDate: homeDateKey(homeCampusTime(DateTime.now())),
      ),
      summary: '1门课程',
      details: <FeatureDetail>[
        FeatureDetail(
          title: '更新后课程',
          subtitle: '10:00 学院路',
          presentation: TodayCoursePresentation(
            time: '10:00-11:35',
            place: '学院路',
          ),
        ),
      ],
    );
    var released = false;
    void releaseAll() {
      if (released) return;
      released = true;
      schedulePause.release();
      todosPause.release();
    }

    addTearDown(releaseAll);
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
      bootstrapByAccount: {
        'fixture-user': sampleBootstrapData(
          todayDetails: const <FeatureDetail>[
            FeatureDetail(
              title: '高等数学',
              subtitle: '08:00 沙河',
              presentation: TodayCoursePresentation(
                time: '08:00-09:35',
                place: '沙河',
              ),
            ),
          ],
          homeTodos: <HomeTodo>[
            HomeTodo(
              id: 'todo-1',
              feature: FeatureId.spoc,
              title: '作业待提交',
              subtitle: '今晚截止',
              statusLabel: '待提交',
              timeLabel: '20:00',
              sortTime: DateTime.utc(2026, 9, 21, 12),
            ),
          ],
        ),
      },
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
      ),
    );
    await accounts.settle(tester);
    await tester.pump();
    expect(find.byType(UbaaMainShell), findsOneWidget);
    expect(find.text('高等数学'), findsOneWidget);
    expect(find.text('作业待提交'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-schedule-skeleton')), findsNothing);
    expect(find.byKey(const ValueKey('home-todos-skeleton')), findsNothing);
    expect(find.text('更新中'), findsNothing);

    releaseAll();
    await tester.pumpAndSettle();
    expect(find.text('更新后课程'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('后端打开期间进入后台，迟到实例等待窗口可见才订阅和恢复', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final events = StreamController<bool>.broadcast();
    final opened = Completer<FakeBridgeAdapter>();
    final accounts = await fixtures.widgetAccounts(tester);
    final client = FakeBridgeSessionClient()..savedSession = true;
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    await tester.pumpWidget(
      buildTestHost(
        backendFactory: () => opened.future,
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
        networkChanges: events.stream,
      ),
    );
    tester.hideApp();
    opened.complete(backend);
    await tester.pump();
    await tester.pump();
    expect(events.hasListener, isFalse);
    expect(client.fetchedCoreSlots, isEmpty);

    tester.showApp(resume: false);
    await accounts.settle(tester);
    await tester.pump();
    expect(events.hasListener, isTrue);
    expect(client.fetchedCoreSlots, isNotEmpty);
    final readsBeforeResumed = client.fetchedCoreSlots.length;

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await accounts.settle(tester);
    await tester.pump();
    expect(client.fetchedCoreSlots.length, readsBeforeResumed);
    await tester.pumpWidget(const SizedBox());
    await events.close();
  });

  testWidgets('本地首页首帧前的恢复事件与启动恢复合并', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final opened = Completer<FakeBridgeAdapter>();
    final accounts = await fixtures.widgetAccounts(tester);
    final client = FakeBridgeSessionClient()..savedSession = true;
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    await tester.pumpWidget(
      buildTestHost(
        backendFactory: () => opened.future,
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
      ),
    );
    tester.hideApp();
    tester.showApp(resume: false);
    opened.complete(backend);
    await accounts.settle(tester);
    await tester.pump();
    expect(find.byType(UbaaMainShell), findsOneWidget);
    expect(client.fetchedCoreSlots, isNotEmpty);
    await tester.pumpWidget(const SizedBox());
  });

  for (final hidden in [AppLifecycleState.hidden, AppLifecycleState.paused]) {
    testWidgets('$hidden 后窗口可见但未获焦点，恢复订阅与重验且获焦点不重复恢复', (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final events = StreamController<bool>.broadcast();
      final accounts = await fixtures.widgetAccounts(tester);
      final client = FakeBridgeSessionClient()..savedSession = true;
      final backend = FakeBridgeAdapter(
        openClientFactory: () => client,
        accountClientFactory: (_, _) => client,
      );
      await tester.pumpWidget(
        buildTestHost(
          backend: backend,
          localAccountStore: accounts,
          preferenceValues: acceptedPrivacyPreferences(),
          networkChanges: events.stream,
        ),
      );
      await accounts.settle(tester);
      await tester.pump();
      expect(events.hasListener, isTrue);

      tester.hideApp(pause: hidden == AppLifecycleState.paused);
      await Future<void>.microtask(() {});
      expect(events.hasListener, isFalse);
      client.fetchedCoreSlots.clear();
      client.foregroundResumes.clear();
      await tester.pump(const Duration(hours: 1));

      tester.showApp(resume: false);
      await accounts.settle(tester);
      await tester.pump();
      expect(events.hasListener, isTrue);
      expect(client.foregroundResumes, [
        (backgroundDuration: const Duration(hours: 1), networkChanged: false),
      ]);
      expect(client.fetchedCoreSlots, isNotEmpty);
      final readsAfterShow = client.fetchedCoreSlots.length;

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await accounts.settle(tester);
      await tester.pump();
      expect(client.foregroundResumes.length, 1);
      expect(client.fetchedCoreSlots.length, readsAfterShow);
      await tester.pumpWidget(const SizedBox());
      expect(events.hasListener, isFalse);
      await events.close();
    });
  }

  testWidgets('仅窗口焦点变化不重启恢复，在途恢复跨隐藏与重新可见不重复并发', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final accounts = await fixtures.widgetAccounts(tester);
    final client = FakeBridgeSessionClient()..savedSession = true;
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );
    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
      ),
    );
    await accounts.settle(tester);
    await tester.pump();
    client.fetchedCoreSlots.clear();
    await tester.pump(const Duration(hours: 1));

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await accounts.settle(tester);
    await tester.pump();
    expect(client.fetchedCoreSlots, isEmpty);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(client.fetchedCoreSlots, isNotEmpty);

    client.fetchedCoreSlots.clear();
    await tester.pump(const Duration(hours: 1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await accounts.settle(tester);
    await tester.pump();
    expect(client.fetchedCoreSlots, isNotEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}
