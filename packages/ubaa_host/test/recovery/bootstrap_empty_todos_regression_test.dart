import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/src/session_bindings.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/privacy.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  testWidgets('BootstrapSnapshot 含空待办列表进入首页时零帧骨架且启动重验后显示空态而非永久卡在骨架', (
    tester,
  ) async {
    final client = FakeBridgeSessionClient(accountId: 'empty-todo-user')
      ..savedSession = true;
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

    final bindings = HostSessionBindings(session: session, now: () => now);
    addTearDown(bindings.dispose);
    void noop() {}
    bindings.homeState.addListener(noop);
    addTearDown(() => bindings.homeState.removeListener(noop));

    await session.bootstrap(triggerStartupRevalidation: true);
    await Future<void>.delayed(Duration.zero);
    client.fetchedCoreSlots.clear();

    now = now.add(const Duration(minutes: 1));
    await session.onForegroundResumed();

    expect(client.fetchedCoreSlots, isEmpty);
  });
}
