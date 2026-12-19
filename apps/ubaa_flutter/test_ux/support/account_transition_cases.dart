part of '../shared_account_process_e2e_test.dart';

const _first = LoginInput(
  username: _username,
  password: 'fixture-password',
  rememberPassword: true,
);
const _second = LoginInput(
  username: 'TEST-0002',
  password: 'fixture-next',
  rememberPassword: true,
);

Future<void> _cliLogin(RealStackTestEnv stack) async {
  await _command(stack, [
    'auth',
    'login',
    '--username',
    _username,
    '--password-stdin',
  ], input: 'fixture-password\n');
}

void transitionCases() {
  testWidgets('登录页核实异号后才能确认清除，取消后仍可重试', (tester) async {
    final stack = (await tester.runAsync(
      () => RealStackTestEnv.create(sharedMaterials: true),
    ))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(stack.dispose);
    });
    final previous = await tester.runAsync(() async {
      await _cliLogin(stack);
      await _command(stack, ['auth', 'logout']);
      return (await stack.localAccountStore.read())!.owner!.id;
    });
    stack.server.ssoSchoolId = 'TEST-0002';
    stack.server.ssoUsername = 'fixture-other';
    await tester.pumpWidget(
      stack.buildHost(credentialVault: stack.credentialVault),
    );
    await pumpUntilReal(
      tester,
      () => find.byType(TextField).evaluate().length >= 2,
    );
    Future<void> submit() async {
      await tester.enterText(find.byType(TextField).at(0), 'TEST-0002');
      await tester.enterText(find.byType(TextField).at(1), 'fixture-next');
      final login = find.widgetWithText(FilledButton, '登录');
      await pumpUntilReal(
        tester,
        () => tester.widget<FilledButton>(login).onPressed != null,
      );
      await tester.ensureVisible(login);
      await tester.tap(login);
      await pumpUntilReal(
        tester,
        () => find.text('清除并切换').evaluate().isNotEmpty,
      );
      expect(find.textContaining('自建日程、偏好设置及保存的密码'), findsOneWidget);
    }

    await submit();
    await tester.tap(find.text('取消'));
    await pumpUntilReal(tester, () => find.text('清除并切换').evaluate().isEmpty);
    expect(
      await tester.runAsync(
        () async => (await stack.localAccountStore.read())!.owner!.id,
      ),
      previous,
    );
    await submit();
    await tester.tap(find.text('清除并切换'));
    await pumpUntilReal(
      tester,
      () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
    );
    expect(
      await tester.runAsync(
        () async => (await stack.localAccountStore.read())!.owner!.username,
      ),
      'TEST-0002',
    );
  });
  for (final multiple in [false, true]) {
    test('无 activeId，历史多账号=$multiple：认证后沿用旧库、密钥和密码，CLI 退出清除日程', () async {
      final stack = await RealStackTestEnv.create(sharedMaterials: true);
      addTearDown(stack.dispose);
      final vault = stack.credentialVault;
      final legacy = await _legacyAccount(
        stack,
        vault,
        _first,
        3,
        signedOut: true,
        multiple: multiple,
      );
      final id = legacy.state.owner!.id;
      final key = await stack.fixtureMaterials.read('cache-key.$id');
      final agenda = File('${stack.configDir.path}/agenda/$id.sqlite');
      await _command(stack, ['agenda', 'unsynced'], expectedExit: 3);
      expect(
        (await stack.localAccountStore.read())!.owner?.id,
        multiple ? null : id,
      );
      expect(await agenda.exists(), isTrue);
      await _cliLogin(stack);
      expect((await stack.localAccountStore.read())!.owner?.id, id);
      expect(await stack.fixtureMaterials.read('cache-key.$id') == key, isTrue);
      expect((await vault.load())?.password == _first.password, isTrue);
      expect(await _unsynced(stack), 1);
      await _command(stack, ['auth', 'logout', '--clear-data']);
      expect(await agenda.exists(), isFalse);
      expect(await stack.fixtureMaterials.read('cache-key.$id'), isNull);
      expect(await vault.load(), isNull);
    });
  }
  test('候选认证失败和取消保留原会话，确认后清空旧数据，退出清除新日程', () async {
    final stack = await RealStackTestEnv.create(sharedMaterials: true);
    addTearDown(stack.dispose);
    final session = _session(stack);
    addTearDown(session.dispose);
    await session.bootstrap(triggerStartupRevalidation: false);
    await session.login(_first, triggerStartupRevalidation: false);
    final id = session.localAccountId!;
    await session.agendaBackend!.openAccount(id);
    await _createTask(session.agendaBackend!);
    final root = stack.configDir.path;
    final original = await File('$root/session.json').readAsBytes();
    final ai = await File('$root/ai/$id.sqlite').create(recursive: true);
    await ai.writeAsString('fixture');
    final credentials = await stack.credentialVault.load();
    final before = (await stack.localAccountStore.capture())!;
    var confirmed = false;
    var prompts = 0;
    final cleared = <String>[];
    session.configureAccountSwitch(
      confirm: () async {
        prompts++;
        return confirmed;
      },
      clearPreferences: (owner) async {
        cleared.add(owner.id);
      },
    );
    Future<void> unchanged() async {
      expect(await stack.localAccountStore.validate(before), isTrue);
      expect(
        base64Encode(await File('$root/session.json').readAsBytes()) ==
            base64Encode(original),
        isTrue,
      );
      expect(await stack.credentialVault.load() == credentials, isTrue);
      expect(await ai.readAsString(), 'fixture');
      expect(await _unsynced(stack), 1);
      expect(cleared, isEmpty);
    }

    await expectLater(
      session.login(_second, triggerStartupRevalidation: false),
      throwsA(isA<BackendException>()),
    );
    expect(prompts, 0);
    await unchanged();
    stack.server.ssoSchoolId = 'TEST-0002';
    stack.server.ssoUsername = 'fixture-other';
    await _command(
      stack,
      ['auth', 'login', '--username', 'TEST-0002', '--password-stdin'],
      input: 'fixture-next\n',
      expectedExit: 2,
    );
    await unchanged();
    await session.login(_second, triggerStartupRevalidation: false);
    expect(prompts, 1);
    await unchanged();
    confirmed = true;
    await session.login(_second, triggerStartupRevalidation: false);
    expect(prompts, 2);
    expect(cleared, [id]);
    expect(await stack.fixtureMaterials.read('cache-key.$id'), isNull);
    for (final folder in ['business-cache', 'ai', 'agenda']) {
      expect(await File('$root/$folder/$id.sqlite').exists(), isFalse);
    }
    final next = session.localAccountId!;
    expect(next, isNot(id));
    await session.agendaBackend!.openAccount(next);
    await _createTask(session.agendaBackend!);
    expect(await _unsynced(stack), 1);
    await session.logout(clearAccount: true);
    expect(await File('$root/agenda/$next.sqlite').exists(), isFalse);
    expect(await stack.credentialVault.load(), isNull);
  });
  test('MCP 撤销后重授相同范围，已连接的 stdio 客户端不能再列出工具', () async {
    final stack = await RealStackTestEnv.create(sharedMaterials: true);
    addTearDown(stack.dispose);
    await _cliLogin(stack);
    final worker = Platform.environment['UBAA_UX_COMMAND_WORKER']!;
    final args = [stack.configDir.path, 'fixture-mcp'];
    Future<void> change(String command) async {
      expect((await Process.run(worker, [...args, command])).exitCode, 0);
    }

    await change('grant');
    final child = await Process.start(worker, [...args, 'serve']);
    addTearDown(child.kill);
    final lines = StreamIterator(
      child.stdout.transform(utf8.decoder).transform(const LineSplitter()),
    );
    var seq = 0;
    Future<dynamic> send(String method, Map<String, dynamic> params) async {
      child.stdin.writeln(
        jsonEncode({
          'jsonrpc': '2.0',
          'id': ++seq,
          'method': method,
          'params': params,
        }),
      );
      expect(
        await lines.moveNext().timeout(const Duration(seconds: 10)),
        isTrue,
      );
      return jsonDecode(lines.current);
    }

    final init = await send('initialize', {
      'protocolVersion': '2025-11-25',
      'capabilities': {},
      'clientInfo': {'name': 'fixture', 'version': '1'},
    });
    expect(init['result']['capabilities']['tools'], isNotNull);
    child.stdin.writeln(
      jsonEncode({'jsonrpc': '2.0', 'method': 'notifications/initialized'}),
    );
    expect((await send('tools/list', {}))['result']['tools'], isNotEmpty);
    await change('revoke');
    await change('grant');
    expect((await send('tools/list', {}))['error'], isNotNull);
    await child.stdin.close();
    expect(await child.exitCode.timeout(const Duration(seconds: 10)), 0);
    await lines.cancel();
  });
}
