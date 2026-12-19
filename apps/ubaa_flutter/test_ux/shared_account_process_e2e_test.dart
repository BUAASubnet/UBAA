import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/src/session_bindings.dart';
import 'package:ubaa_platform/shared_accounts.dart'
    show AiProfile, AiProfileStore;
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import 'support/real_stack_app.dart';

part 'support/account_transition_cases.dart';

const _username = 'TEST-0001';
const _title = '跨进程自建日程';

Future<Map<String, dynamic>> _command(
  RealStackTestEnv stack,
  List<String> args, {
  String? input,
  int expectedExit = 0,
}) async {
  final worker = Platform.environment['UBAA_UX_COMMAND_WORKER'];
  if (worker == null ||
      worker.isEmpty ||
      !File(worker).isAbsolute ||
      !File(worker).existsSync()) {
    throw StateError('缺少本次构建的 Rust 合成命令，请通过 just ux-e2e 运行');
  }
  final child = await Process.start(worker, [stack.configDir.path, ...args]);
  final output = utf8.decoder.bind(child.stdout).join();
  final errors = utf8.decoder.bind(child.stderr).join();
  if (input != null) child.stdin.write(input);
  await child.stdin.close();
  try {
    final code = await child.exitCode.timeout(const Duration(seconds: 15));
    final result = await output;
    final diagnostic = await errors;
    expect(code, expectedExit, reason: '${args.first} ${args[1]}：$diagnostic');
    final envelope = jsonDecode(result) as Map<String, dynamic>;
    expect(envelope['ok'], expectedExit == 0);
    return envelope;
  } finally {
    child.kill();
  }
}

Future<int> _unsynced(RealStackTestEnv stack) async {
  final result = await _command(stack, ['agenda', 'unsynced']);
  return result['data']['count'] as int;
}

AppSession _session(RealStackTestEnv stack) => AppSession(
  configDir: stack.configDir.path,
  localAccountStore: stack.localAccountStore,
  credentialVault: stack.credentialVault,
);

final class _Widgets implements ScheduleWidgetGateway {
  final owners = <String?>[];

  @override
  Future<String> begin(String? owner) async {
    owners.add(owner);
    return owners.length.toString();
  }

  @override
  Future<void> publish(String scope, ScheduleWidgetSnapshot snapshot) async {}
}

void main() {
  transitionCases();
  test('桌面凭据和助手材料共用代次，过期写入不能覆盖新值', () async {
    final stack = await RealStackTestEnv.create(sharedMaterials: true);
    addTearDown(stack.dispose);
    final accounts = stack.localAccountStore;
    final vault = stack.credentialVault;
    const saved = Credential(
      username: _username,
      password: 'fixture-password',
      autoLogin: true,
    );
    await vault.save(saved);
    await accounts.retain(_username, retainSession: true);
    final snapshot = (await accounts.capture())!;
    expect(await vault.readForRestore(snapshot), saved);
    final profiles = AiProfileStore.fromSnapshot(accounts, snapshot);
    await profiles.save(
      const AiProfile(
        id: '',
        name: '合成模型',
        baseUrl: 'http://127.0.0.1:8080',
        model: 'fixture',
        apiKey: '',
      ),
    );
    expect((await profiles.load()).single.model, 'fixture');
    expect(await profiles.assistantEnabled(), isTrue);
    await profiles.setAssistantEnabled(false);
    expect(await profiles.assistantEnabled(), isFalse);
    await profiles.saveVerifiedSyncCode(null, 'a' * 64);
    await expectLater(
      profiles.saveVerifiedSyncCode(null, 'b' * 64),
      throwsA(isA<LocalAccountConflict>()),
    );
    expect(await profiles.syncCode(), 'a' * 64);
    await accounts.retain(_username, retainSession: true);
    final renewed = (await accounts.capture())!;
    expect(await vault.readForRestore(snapshot), isNull);
    expect(await vault.readForRestore(renewed), saved);
    await expectLater(
      profiles.syncCode(),
      throwsA(isA<LocalAccountConflict>()),
    );
    expect(
      await AiProfileStore.fromSnapshot(accounts, renewed).syncCode(),
      'a' * 64,
    );
    await expectLater(
      accounts.revokeIfCurrent(snapshot),
      throwsA(isA<LocalAccountConflict>()),
    );
    expect((await accounts.revokeIfCurrent(renewed)).canRestore, isFalse);
    await vault.clear();
    expect(await vault.load(), isNull);
    expect(await vault.readForRestore(snapshot), isNull);
    await expectLater(
      profiles.setAssistantEnabled(true),
      throwsA(isA<LocalAccountConflict>()),
    );
  });

  for (final version in [1, 2]) {
    testWidgets('旧版 v$version：CLI 沿用原会话，宿主读回缓存与日程，退出撤销旧许可', (tester) async {
      final stack = (await tester.runAsync(
        () => RealStackTestEnv.create(sharedMaterials: true),
      ))!;
      addTearDown(() async {
        stack.server.releaseAll();
        await tester.pumpWidget(const SizedBox());
        await tester.runAsync(stack.dispose);
      });
      final accounts = stack.localAccountStore;
      final vault = stack.credentialVault;
      final input = LoginInput(
        username: _username,
        password: 'fixture-password',
        rememberPassword: true,
        autoLogin: version == 1,
      );
      final exam = stack.server.examCourseTitle;
      final legacy = (await tester.runAsync(
        () => _legacyAccount(stack, vault, input, version),
      ))!;
      final alias = legacy.state.account!.id;
      final keyName = 'cache-key.$alias';
      final originalKey = (await tester.runAsync(
        () => stack.fixtureMaterials.read(keyName),
      ))!;
      bool passwordLogin() => stack.server.requests.any(
        (r) => r.method == 'POST' && Uri.parse(r.url).path == '/login',
      );
      expect(passwordLogin(), isTrue);
      stack.server.requests.clear();
      await tester.runAsync(() async {
        expect(await _unsynced(stack), 1);
        final profile = await _command(stack, ['user', 'show']);
        expect(profile['data']['name'], 'Fixture User');
      });
      stack.server.examCourseTitle = '刷新后的考试';
      stack.server.holdPath('/exams.do');
      await tester.pumpWidget(stack.buildHost(credentialVault: vault));
      await pumpUntilReal(
        tester,
        () =>
            find.text(exam).evaluate().isNotEmpty &&
            find.text(_title).evaluate().isNotEmpty,
        reason: '未返回新考试前，旧缓存与本地日程应同时出现在首页',
      );
      stack.server.releaseAll();
      await pumpUntilReal(
        tester,
        () => find.text(stack.server.examCourseTitle).evaluate().isNotEmpty,
      );
      expect(passwordLogin(), isFalse);
      await tester.runAsync(() async {
        expect(await accounts.validate(legacy, authoritative: true), isTrue);
        expect(
          await stack.fixtureMaterials.read(keyName) == originalKey,
          isTrue,
        );
        final saved = (await vault.load())!;
        expect(saved.username, _username);
        expect(saved.password == input.password, isTrue);
        expect(saved.autoLogin, input.autoLogin);
        expect(await vault.readForRestore(legacy) != null, input.autoLogin);
        await _command(stack, ['auth', 'logout']);
        expect(await accounts.validate(legacy), isFalse);
        expect(await vault.readForRestore(legacy), isNull);
        final index = jsonDecode(
          (await stack.fixtureMaterials.read('account-state.v1'))!,
        ) as Map<String, dynamic>;
        expect(index['canRestore'], isFalse);
        expect(index['revision'], legacy.state.generation + 1);
        expect(index['owner']['dataId'], alias);
        await _command(stack, ['user', 'show'], expectedExit: 3);

        // 同号显式重登不得保存本次命令输入，也不能复活退出前的恢复许可。
        await _command(stack, [
          'auth',
          'login',
          '--username',
          _username,
          '--password-stdin',
        ], input: 'fixture-cli-input\n');
        final current = (await accounts.capture())!;
        expect(current.state.account?.id, alias);
        expect(
          await stack.fixtureMaterials.read(keyName) == originalKey,
          isTrue,
        );
        expect((await vault.load())?.password == input.password, isTrue);
        expect(await vault.readForRestore(current) != null, input.autoLogin);
        expect(await vault.readForRestore(legacy), isNull);
      });
    });
  }

  testWidgets('真 FFI 跨进程：图形退出后 CLI 重新激活双库，CLI 退出后图形前台撤销小组件', (tester) async {
    final stack = (await tester.runAsync(
      () => RealStackTestEnv.create(sharedMaterials: true),
    ))!;
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(stack.dispose);
    });
    await tester.runAsync(() async {
      final session = _session(stack);
      try {
        await session.bootstrap(triggerStartupRevalidation: false);
        const input = LoginInput(
          username: _username,
          password: 'fixture-password',
          rememberPassword: true,
        );
        await session.login(input, triggerStartupRevalidation: false);
        final accountId = session.localAccountId!;
        final agenda = session.agendaBackend!;
        await agenda.openAccount(accountId);
        await _createTask(agenda);
        final before = (await stack.localAccountStore.read())!.generation;
        await session.reauthenticateInPlace(input);
        expect((await stack.localAccountStore.read())!.generation, before + 1);
        expect(await agenda.unsyncedCount(), 1);
        await session.logout();
        expect((await stack.localAccountStore.read())!.generation, before + 2);
        await _command(stack, [
          'auth',
          'login',
          '--username',
          _username,
          '--password-stdin',
        ], input: 'fixture-password\n');
        expect((await stack.localAccountStore.read())!.account?.id, accountId);
        expect((await stack.localAccountStore.read())!.generation, before + 3);
        final profile = await _command(stack, ['user', 'show']);
        expect(profile['data']['name'], 'Fixture User');
        expect(await _unsynced(stack), 1);
      } finally {
        await session.dispose();
      }

      final restarted = _session(stack);
      try {
        await restarted.bootstrap(triggerStartupRevalidation: false);
        expect(restarted.phase.value, AppPhase.home);
        expect(
          restarted.store.homeTodos.value.data?.map((todo) => todo.title),
          contains(_title),
        );
        final agendaService = AgendaService(restarted.agendaBackend!);
        final bindings = HostSessionBindings(session: restarted);
        try {
          await agendaService.openAccount(restarted.localAccountId!);
          bindings.onAgendaStoreOpened(agendaService);
          await _checkCliAgendaWatermark(stack, restarted, bindings);
        } finally {
          bindings.dispose();
          await agendaService.dispose();
        }
      } finally {
        await restarted.dispose();
      }
      expect(await _unsynced(stack), 2);
    });

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final widgets = _Widgets();
    await tester.pumpWidget(stack.buildHost(scheduleWidgetGateway: widgets));
    await pumpUntilReal(
      tester,
      () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
    );
    await pumpUntilReal(
      tester,
      () => widgets.owners.whereType<String>().isNotEmpty,
    );
    Future<void> expectForegroundInvalidation() async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await pumpUntilReal(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );
      expect(widgets.owners.last, isNull);
    }

    await tester.runAsync(() async {
      await _command(stack, ['auth', 'logout']);
      final revoked = await _command(stack, [
        'agenda',
        'unsynced',
      ], expectedExit: 3);
      expect(revoked['error']['code'], 'registration_required');
      expect(revoked.containsKey('data'), isFalse);
    });
    await expectForegroundInvalidation();

    await tester.enterText(find.byType(TextField).at(0), _username);
    await tester.enterText(find.byType(TextField).at(1), 'fixture-password');
    final button = find.widgetWithText(FilledButton, '登录');
    await pumpUntilReal(
      tester,
      () => tester.widget<FilledButton>(button).onPressed != null,
      reason: '输入账号和密码后应允许重新登录',
    );
    await tester.ensureVisible(button);
    await tester.tap(button);
    await pumpUntilReal(
      tester,
      () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      reason: '重新登录原账号后再次进入主页',
    );
    await tester.runAsync(() async {
      stack.server.ssoUsername = 'fixture-other';
      stack.server.ssoSchoolId = 'TEST-0002';
      await _command(stack, [
        'auth',
        'login',
        '--username',
        'TEST-0002',
        '--clear-previous',
        '--password-stdin',
      ], input: 'fixture-password\n');
      expect(
        (await stack.localAccountStore.read())?.account?.username,
        'TEST-0002',
      );
      expect(await _unsynced(stack), 0);
    });
    await expectForegroundInvalidation();
  }, timeout: const Timeout(Duration(minutes: 2)));
}

Future<void> _checkCliAgendaWatermark(
  RealStackTestEnv stack,
  AppSession session,
  HostSessionBindings bindings,
) async {
  final store = session.store;
  await store.syncMutationSeq();
  final initialRevision = bindings.agendaRevision.value;
  final cacheSeq = store.lastSeenMutationSeq;
  final businessSlot = store.dynamicSlot<FeatureResult>(const YgdkRecordsKey());
  businessSlot.seed(const FeatureResult.empty(), updatedAt: DateTime.now());
  const title = 'CLI 新建待办';
  final due = DateTime.now().toUtc().add(const Duration(hours: 2));
  await _command(
    stack,
    ['agenda', 'create', '--input', '-', '--confirm-local-write'],
    input: jsonEncode({
      'kind': 'task',
      'title': title,
      'due': '${due.toIso8601String().split('.').first}Z',
    }),
  );
  await session.onForegroundResumed();
  expect(bindings.agendaRevision.value, initialRevision + 1);
  expect(store.lastSeenMutationSeq, cacheSeq);
  expect(businessSlot.value.stale, isFalse);
  expect(
    store.homeTodos.value.data?.map((todo) => todo.title),
    contains(title),
  );
}

Future<void> _createTask(AgendaBackend agenda) async {
  final now = DateTime.now().toUtc();
  AgendaTime time(DateTime value) => AgendaTime(
    rfc3339:
        '${value.add(const Duration(hours: 8)).toIso8601String().split('.').first}+08:00',
    timezone: 'Asia/Shanghai',
  );
  await agenda.create(
    AgendaDraft(
      content: AgendaContent(
        kind: AgendaKind.task,
        title: _title,
        due: time(now.add(const Duration(hours: 2))),
        allDay: false,
      ),
      exdates: const [],
    ),
    time(now),
  );
}

// 会话、密钥、缓存和日程由正式入口生成，只把共享索引写成旧版格式。
Future<LocalAccountSnapshot> _legacyAccount(
  RealStackTestEnv stack,
  CredentialVault vault,
  LoginInput input,
  int version, {
  bool signedOut = false,
  bool multiple = false,
}) async {
  final accounts = stack.localAccountStore;
  final session = AppSession(
    configDir: stack.configDir.path,
    localAccountStore: accounts,
    credentialVault: vault,
  );
  try {
    await session.bootstrap(triggerStartupRevalidation: false);
    await session.login(input, triggerStartupRevalidation: false);
    await session.store.refreshCoreSlot(CoreSlotId.exams);
    final agenda = session.agendaBackend!;
    await agenda.openAccount(session.localAccountId!);
    await _createTask(agenda);
  } finally {
    await session.dispose();
  }
  final before = (await accounts.capture())!;
  final state = before.state;
  final account = state.account!;
  await stack.fixtureMaterials.write(
    'account-index.v1',
    jsonEncode({
      'version': version,
      'generation': state.generation,
      'activeId': signedOut ? null : account.id,
      'canRestore': !signedOut && state.canRestore,
      'accounts': [
        if (multiple) {'id': 'b' * 32, 'username': 'old-other'},
        {
          'id': account.id,
          'username': account.username,
          if (version == 2) 'cacheKeyPending': false,
        },
      ],
    }),
  );
  await stack.fixtureMaterials.delete('account-state.v1');
  return before;
}
