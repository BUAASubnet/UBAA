import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/lifecycle.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/recovery.dart' as fixtures;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('宿主网络提示通知会话恢复连接与重验，后台停订阅，销毁后不再回调', (tester) async {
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
    await tester.pumpAndSettle();
    final startupCoreReads = client.fetchedCoreSlots.length;
    expect(startupCoreReads, greaterThan(0));
    expect(events.hasListener, isTrue);

    tester.hideApp(pause: true);
    await tester.pump();
    expect(events.hasListener, isFalse);
    events.add(true);
    client.fetchedCoreSlots.clear();
    await tester.pump(const Duration(hours: 1));
    expect(client.networkChangedCalls, isEmpty);

    tester.showApp();
    await accounts.settle(tester);
    await tester.pumpAndSettle();
    expect(events.hasListener, isTrue);
    expect(client.fetchedCoreSlots, isNotEmpty);

    events.add(false);
    await tester.pump();
    expect(
      tester
          .widget<UbaaMainShell>(find.byType(UbaaMainShell))
          .host
          .homeStateListenable!
          .value
          .offline,
      isTrue,
    );

    client.onFetchCoreSlot = (id, _, _) async => null;
    events.add(true);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<UbaaMainShell>(find.byType(UbaaMainShell))
          .host
          .homeStateListenable!
          .value
          .offline,
      isFalse,
    );
    expect(client.networkChangedCalls, [true]);

    await tester.pumpWidget(const SizedBox());
    expect(events.hasListener, isFalse);
    events.add(true);
    await tester.pump(const Duration(minutes: 10));
    expect(client.networkChangedCalls, [true]);
    await events.close();
  });

  testWidgets('LocalNetworkMonitor 前台恢复：先通知 Core 再重验，无 800ms 重复事件，支持离线与复网切换', (
    tester,
  ) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final rawEvents = StreamController<Set<String>>.broadcast();
    addTearDown(rawEvents.close);
    var currentNetwork = const <String>{'wifi'};
    final monitor = LocalNetworkMonitor(
      readState: () async => currentNetwork,
      events: rawEvents.stream,
    );
    addTearDown(monitor.dispose);

    final accounts = await fixtures.widgetAccounts(tester);
    final client = _OrderRecordingClient()..savedSession = true;
    final backend = FakeBridgeAdapter(
      openClientFactory: () => client,
      accountClientFactory: (_, _) => client,
    );

    await tester.pumpWidget(
      buildTestHost(
        backend: backend,
        localAccountStore: accounts,
        preferenceValues: acceptedPrivacyPreferences(),
        networkMonitor: monitor,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    bool isOffline() => tester
        .widget<UbaaMainShell>(find.byType(UbaaMainShell))
        .host
        .homeStateListenable!
        .value
        .offline;

    expect(isOffline(), isFalse);
    expect(rawEvents.hasListener, isTrue);

    // 场景 1：后台停留 1 小时并从 WiFi 切换至 5G。
    tester.hideApp(pause: true);
    await tester.pump();
    expect(rawEvents.hasListener, isFalse);
    client.fetchedCoreSlots.clear();
    client.foregroundResumes.clear();
    client.networkChangedCalls.clear();
    client.order.clear();
    currentNetwork = const <String>{'mobile'};
    await tester.pump(const Duration(hours: 1));

    tester.showApp();
    await accounts.settle(tester);
    await tester.pump(const Duration(seconds: 2));

    expect(rawEvents.hasListener, isTrue);
    expect(isOffline(), isFalse);
    expect(client.foregroundResumes, [
      (backgroundDuration: const Duration(hours: 1), networkChanged: true),
    ]);
    expect(client.fetchedCoreSlots, isNotEmpty);
    // 所有本次恢复触发的 slot fetch 均同步发生在 onForegroundResumed 之后。
    expect(client.order.first, 'resume');
    expect(client.order.where((entry) => entry == 'resume'), hasLength(1));
    expect(
      client.order.where((entry) => entry.startsWith('fetch:')),
      isNotEmpty,
    );
    // monitor.resume() 已提交基线，800ms 后不再重复发 onNetworkChanged(true)。
    expect(client.networkChangedCalls, isEmpty);

    // 场景 2：后台期间断网 -> 恢复前台立即显示离线且不触发 Core 恢复或槽位重验。
    tester.hideApp(pause: true);
    await tester.pump();
    client.fetchedCoreSlots.clear();
    client.foregroundResumes.clear();
    currentNetwork = const <String>{};
    await tester.pump(const Duration(hours: 1));

    tester.showApp();
    await accounts.settle(tester);
    await tester.pump(const Duration(seconds: 2));

    expect(isOffline(), isTrue);
    expect(client.foregroundResumes, isEmpty);
    expect(client.fetchedCoreSlots, isEmpty);
    expect(client.networkChangedCalls, isEmpty);

    // 场景 3：离线切入后台，后台期间恢复联网 -> 回前台立即清除离线态、通知 Core 并重验。
    tester.hideApp(pause: true);
    await tester.pump();
    client.fetchedCoreSlots.clear();
    client.foregroundResumes.clear();
    client.order.clear();
    currentNetwork = const <String>{'wifi'};
    await tester.pump(const Duration(hours: 1));

    tester.showApp();
    await accounts.settle(tester);
    await tester.pump(const Duration(seconds: 2));

    expect(isOffline(), isFalse);
    expect(client.foregroundResumes, [
      (backgroundDuration: const Duration(hours: 1), networkChanged: true),
    ]);
    expect(client.fetchedCoreSlots, isNotEmpty);
    expect(client.order.first, 'resume');
    expect(client.order.where((entry) => entry == 'resume'), hasLength(1));
    expect(
      client.order.where((entry) => entry.startsWith('fetch:')),
      isNotEmpty,
    );
    expect(client.networkChangedCalls, isEmpty);

    await tester.pumpWidget(const SizedBox());
    expect(rawEvents.hasListener, isFalse);
  });

  testWidgets('LocalNetworkMonitor 在途恢复期间重新退后台时丢弃过期恢复结果', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final rawEvents = StreamController<Set<String>>.broadcast();
    addTearDown(rawEvents.close);
    Completer<Set<String>>? pendingRead;
    var readCount = 0;
    final monitor = LocalNetworkMonitor(
      readState: () {
        readCount++;
        if (readCount == 1) return Future.value(const <String>{'wifi'});
        final gate = Completer<Set<String>>();
        pendingRead = gate;
        return gate.future;
      },
      events: rawEvents.stream,
    );
    addTearDown(monitor.dispose);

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
        networkMonitor: monitor,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    // 进入后台 -> 触发可见（发起异步 monitor.resume）-> 在 readState 返回前再次退后台。
    tester.hideApp(pause: true);
    await tester.pump();
    client.fetchedCoreSlots.clear();
    client.foregroundResumes.clear();
    await tester.pump(const Duration(hours: 1));

    tester.showApp(resume: false);
    await tester.pump();
    expect(pendingRead, isNotNull);
    expect(rawEvents.hasListener, isFalse);

    tester.hideApp(pause: true);
    await tester.pump();

    // 迟到的 readState 返回，应因 generation 过期与 _wasBackgrounded 被完全忽略。
    pendingRead!.complete(const <String>{'mobile'});
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));

    expect(rawEvents.hasListener, isFalse);
    expect(client.foregroundResumes, isEmpty);
    expect(client.fetchedCoreSlots, isEmpty);

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('1小时后台切网后短暂恢复即退后台，2秒后再次恢复仍保留1小时时长与换网标记', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final rawEvents = StreamController<Set<String>>.broadcast();
    addTearDown(rawEvents.close);
    Completer<Set<String>>? cancelledRead;
    var readCount = 0;
    final monitor = LocalNetworkMonitor(
      readState: () {
        readCount++;
        if (readCount == 1) return Future.value(const <String>{'wifi'});
        if (readCount == 2) {
          final gate = Completer<Set<String>>();
          cancelledRead = gate;
          return gate.future;
        }
        return Future.value(const <String>{'mobile'});
      },
      events: rawEvents.stream,
    );
    addTearDown(monitor.dispose);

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
        networkMonitor: monitor,
      ),
    );
    await accounts.settle(tester);
    await tester.pumpAndSettle();

    // WiFi 下进入后台 1 小时。
    tester.hideApp(pause: true);
    await tester.pump();
    client.fetchedCoreSlots.clear();
    client.foregroundResumes.clear();
    client.networkChangedCalls.clear();
    await tester.pump(const Duration(hours: 1));

    // 短暂回到前台发起 monitor.resume()，在结果返回前重新退后台。
    tester.showApp(resume: false);
    await tester.pump();
    expect(cancelledRead, isNotNull);

    tester.hideApp(pause: true);
    await tester.pump();

    // 迟到的 5G 结果返回，不得覆盖 monitor._committed，也不得触发恢复。
    cancelledRead!.complete(const <String>{'mobile'});
    await tester.pump();
    expect(client.foregroundResumes, isEmpty);
    expect(client.fetchedCoreSlots, isEmpty);

    // 2 秒后再次回到前台，Core 必须收到 >= 1 小时后台时长与 networkChanged: true。
    await tester.pump(const Duration(seconds: 2));
    tester.showApp();
    await accounts.settle(tester);
    await tester.pump(const Duration(seconds: 2));

    expect(client.foregroundResumes, hasLength(1));
    expect(
      client.foregroundResumes.single.backgroundDuration,
      greaterThanOrEqualTo(const Duration(hours: 1)),
    );
    expect(client.foregroundResumes.single.networkChanged, isTrue);
    expect(client.fetchedCoreSlots, isNotEmpty);
    expect(client.networkChangedCalls, isEmpty);
    expect(rawEvents.hasListener, isTrue);

    await tester.pumpWidget(const SizedBox());
  });
}

final class _OrderRecordingClient extends FakeBridgeSessionClient {
  final List<String> order = <String>[];

  @override
  void onForegroundResumed({
    required Duration backgroundDuration,
    required bool networkChanged,
  }) {
    order.add('resume');
    super.onForegroundResumed(
      backgroundDuration: backgroundDuration,
      networkChanged: networkChanged,
    );
  }

  @override
  Future<Object?> fetchCoreSlot(
    CoreSlotId id, {
    String? scopeKey,
    bool forceRefresh = false,
    RequestCancellation? cancellation,
  }) {
    order.add('fetch:${id.name}');
    return super.fetchCoreSlot(
      id,
      scopeKey: scopeKey,
      forceRefresh: forceRefresh,
      cancellation: cancellation,
    );
  }
}
