import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:ubaa_app/ubaa_app.dart';

import 'package:ubaa_test_support/ubaa_test_support.dart';

const _login = LoginInput(
  username: 'fixture-user',
  password: 'fixture-password',
);

void main() {
  test('助手通知区分同号原地换绑、显式登录前拆除、登出和销毁', () async {
    final accounts = await savedAccounts();
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(),
      localAccountStore: accounts,
    );
    addTearDown(session.dispose);
    final events = <AiService?>[];
    session.assistantListenable.addListener(() {
      expect(session.assistantListenable.value, same(session.assistant));
      events.add(session.assistant);
    });
    await session.bootstrap(triggerStartupRevalidation: false);
    await session.setAssistantEnabled(true);
    final first = session.assistant!;
    final generation = session.current.sessionId;
    await expectLater(
      session.reauthenticateInPlace(
        const LoginInput(
          username: 'another-user',
          password: 'fixture-password',
        ),
      ),
      throwsA(isA<BackendException>()),
    );
    expect(events, [first]);
    await session.reauthenticateInPlace(_login);
    final rebound = session.assistant!;
    expect(rebound, isNot(same(first)));
    expect(session.current.sessionId, generation);
    expect(events, [first, rebound]);
    await session.login(_login, triggerStartupRevalidation: false);
    final replacement = session.assistant!;
    expect(session.current.sessionId, greaterThan(generation));
    expect(events, [first, rebound, null, replacement]);
    final logout = session.logout();
    expect(events.last, isNull);
    await logout;
    await session.login(_login, triggerStartupRevalidation: false);
    final last = session.assistant!;
    await session.dispose();
    expect(events, [first, rebound, null, replacement, null, last, null]);
  });

  test('账号失效在登录页切换前撤销并通知助手', () async {
    final client = FakeBridgeSessionClient();
    final session = AppSession(
      configDir: '/fixture',
      bridge: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
      localAccountStore: await savedAccounts(),
    );
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await session.setAssistantEnabled(true);
    final previous = session.assistant!;
    final login = Completer<void>();
    final removals = <AppPhase>[];
    session.phase.addListener(() {
      if (session.phase.value == AppPhase.login) login.complete();
    });
    session.assistantListenable.addListener(() {
      if (session.assistant == null) removals.add(session.phase.value);
    });
    client.emitEvent(const AccountInvalidatedEvent(reason: '账号失效'));
    await login.future;
    expect(removals, [AppPhase.home]);
    await expectLater(previous.profiles(), throwsA(isA<AiException>()));
  });
}
