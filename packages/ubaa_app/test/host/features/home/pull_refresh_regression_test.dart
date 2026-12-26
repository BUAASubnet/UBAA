import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/host_harness.dart';

const _account = 'b1b2c3d4e5f678901234567890abcdef';

ReadResult<BridgeTodaySchedule> _course(String title) {
  final now = DateTime.now();
  final date = homeDateKey(homeCampusTime(now));
  return ReadResult<BridgeTodaySchedule>(
    evidence: DataEvidence(
      accountId: _account,
      origin: DataOrigin.online,
      fetchedAt: now,
      complete: true,
      savedForOffline: true,
      scopeDate: date,
    ),
    data: BridgeTodaySchedule(
      date: date,
      classes: [TodayClass(bizName: title, time: '10:00-11:35', place: '合成教室')],
    ),
  );
}

void main() {
  testWidgets('首页下拉期间保留原课程，强制重读今日课表和待办来源后更新课程', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final client = FakeBridgeSessionClient(accountId: _account)
      ..savedSession = true
      ..remoteCoreData[CoreSlotId.scheduleToday] = _course('合成原课程');
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(id: _account, username: '合成账号'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('合成原课程'), findsOneWidget);
    final gate = AsyncPause();
    final forced = <CoreSlotId>[];
    client.onFetchCoreSlot = (id, force, _) async {
      if (force) forced.add(id);
      if (id == CoreSlotId.scheduleToday) {
        await gate.pause();
        return _course('合成新课程');
      }
      return null;
    };
    await tester.drag(
      find.byKey(const ValueKey('home-scroll')),
      const Offset(0, 450),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      forced,
      containsAll([
        CoreSlotId.scheduleToday,
        CoreSlotId.exams,
        CoreSlotId.spocAssignments,
      ]),
    );
    expect(find.text('合成原课程'), findsOneWidget);
    expect(find.byKey(const ValueKey('home-schedule-skeleton')), findsNothing);
    gate.release();
    await tester.pumpAndSettle();
    expect(find.text('合成原课程'), findsNothing);
    expect(find.text('合成新课程'), findsOneWidget);
    expect(client.prepareManualRetryCalls, 0);
    expect(client.resetNetworkRoutingCalls, 0);
  });

  testWidgets(
    '首页存在失败槽位时下拉刷新仅调用一次 prepareManualRetry，且不调用 resetNetworkRouting',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      var failReads = true;
      final client = FakeBridgeSessionClient(accountId: _account)
        ..savedSession = true;
      client.onFetchCoreSlot = (id, _, _) async {
        if (failReads &&
            (id == CoreSlotId.scheduleToday ||
                id == CoreSlotId.exams ||
                id == CoreSlotId.spocAssignments)) {
          throw const BackendException(UbaaErrorCode.networkError);
        }
        return id == CoreSlotId.scheduleToday
            ? _course('恢复后课程')
            : client.defaultCoreValue(id);
      };

      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(
            openClientFactory: () => client,
            accountClientFactory: (_, _) => client,
          ),
          localAccountStore: MemoryLocalAccountStore(
            initialAccount: const LocalAccount(id: _account, username: '合成账号'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 启动后台重验不调用 prepareManualRetry
      expect(client.prepareManualRetryCalls, 0);

      // 多个首页槽位均失败时，下拉刷新仅调用一次 prepareManualRetry
      failReads = false;
      await tester.drag(
        find.byKey(const ValueKey('home-scroll')),
        const Offset(0, 450),
      );
      await tester.pumpAndSettle();

      expect(client.prepareManualRetryCalls, 1);
      expect(client.resetNetworkRoutingCalls, 0);
      expect(find.text('恢复后课程'), findsOneWidget);

      // 恢复健康后再下拉刷新不再调用 prepareManualRetry
      await tester.drag(
        find.byKey(const ValueKey('home-scroll')),
        const Offset(0, 450),
      );
      await tester.pumpAndSettle();

      expect(client.prepareManualRetryCalls, 1);
      expect(client.resetNetworkRoutingCalls, 0);
    },
  );

  testWidgets('宿主透出 needsInteractionReason、connectionStatus 与 onReconnect', (
    tester,
  ) async {
    final client = FakeBridgeSessionClient(accountId: _account)
      ..savedSession = true;
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(id: _account, username: '合成账号'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    var shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(shell.host.needsInteractionReason, isNull);
    expect(shell.host.onReconnect, isNotNull);
    shell.host.onReconnect!();
    await tester.pumpAndSettle();
    expect(client.resetNetworkRoutingCalls, 1);

    client.emitEvent(
      const AuthNeedsInteractionEvent(reason: 'l0b_keystore_unavailable'),
    );
    await tester.pumpAndSettle();

    shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
    expect(shell.host.needsInteractionReason, '无法读取已保存密码，请重新验证或稍后重试');
    expect(shell.host.connectionStatus, '无法读取已保存密码，请重新验证或稍后重试');
    expect(
      find.byKey(const ValueKey<String>('shell-reauth-banner')),
      findsOneWidget,
    );
    expect(find.text('无法读取已保存密码，请重新验证或稍后重试'), findsOneWidget);
    expect(find.text('重新验证'), findsOneWidget);
  });
}
