import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/recovery.dart' as fixtures;
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets(
    'paused -> inactive -> resumed 跨 inactive 保留后台时长，仅在 resumed 触发一次前景恢复且不重置路由',
    (tester) async {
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
      await tester.pumpAndSettle();
      client.foregroundResumes.clear();
      client.fetchedCoreSlots.clear();

      // 短暂后台（>= 3s）：paused 持续 4 秒，经 inactive 停留 1 秒后 resumed。
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(seconds: 4));

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 1));
      expect(client.foregroundResumes, isEmpty);
      expect(client.fetchedCoreSlots, isEmpty);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await accounts.settle(tester);
      await tester.pump();

      expect(client.foregroundResumes, [
        (backgroundDuration: const Duration(seconds: 5), networkChanged: false),
      ]);
      expect(client.resetNetworkRoutingCalls, 0);

      // 重复 resumed 不二次触发前景恢复。
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(client.foregroundResumes, hasLength(1));

      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('inactive -> resumed（未经过 paused/hidden）不误判为后台恢复且不中断网络监听', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final events = StreamController<bool>.broadcast();
    addTearDown(events.close);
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
    await tester.pumpAndSettle();
    client.foregroundResumes.clear();
    client.fetchedCoreSlots.clear();

    // 模拟系统通知栏下拉 / 权限弹窗：inactive 持续 10 秒后直接 resumed。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump(const Duration(seconds: 10));
    expect(events.hasListener, isTrue);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await accounts.settle(tester);
    await tester.pump();

    expect(events.hasListener, isTrue);
    expect(client.foregroundResumes, isEmpty);
    expect(client.fetchedCoreSlots, isEmpty);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('单一生命周期观察者完整转发后台挂起、桌面小组件发布与恢复链接读取回调', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    const launchChannel = MethodChannel('cn.edu.buaa.ubaa/widget-launch');
    var widgetTakes = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      launchChannel,
      (call) async {
        expect(call.method, 'take');
        widgetTakes++;
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        launchChannel,
        null,
      ),
    );

    final gateway = _RecordingWidgetGateway();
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
        scheduleWidgetGateway: gateway,
        widgetLaunchChannel: WidgetLaunchChannel(),
      ),
    );
    await accounts.settle(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(widgetTakes, 1);
    final publishedBeforeBackground = gateway.publishCount;

    // 仅 inactive -> resumed 仍触发小组件链接检查，但不触发后台发布或后台恢复。
    client.foregroundResumes.clear();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(widgetTakes, 2);
    expect(client.foregroundResumes, isEmpty);
    expect(gateway.publishCount, publishedBeforeBackground);

    // 进入后台（paused）：触发 _bindings.onBackgrounded()（停止边界定时刷新）与小组件立即发布。
    client.fetchedCoreSlots.clear();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    await accounts.settle(tester);
    expect(gateway.publishCount, greaterThan(publishedBeforeBackground));

    // 后台停留超过 25 小时跨校园午夜期间，边界定时器已暂停，不提前发起 scheduleToday 拉取。
    await tester.pump(const Duration(hours: 25));
    expect(client.fetchedCoreSlots, isEmpty);

    // 经 inactive 回到 resumed：恢复 _bindings 前台状态、触发小组件链接读取并触发前景恢复。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(widgetTakes, 2);
    expect(client.foregroundResumes, isEmpty);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await accounts.settle(tester);
    await tester.pump();
    expect(widgetTakes, 3);
    expect(client.foregroundResumes, hasLength(1));
    expect(
      client.foregroundResumes.single.backgroundDuration,
      greaterThanOrEqualTo(const Duration(hours: 25)),
    );
    expect(
      tester.widget<UbaaMainShell>(find.byType(UbaaMainShell)).host.homeState,
      isNotNull,
    );

    await tester.pumpWidget(const SizedBox());
  });
}

final class _RecordingWidgetGateway implements ScheduleWidgetGateway {
  int publishCount = 0;

  @override
  Future<String> begin(String? owner) async => 'scope';

  @override
  Future<void> publish(String scope, ScheduleWidgetSnapshot snapshot) async {
    publishCount++;
  }
}
