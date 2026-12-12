import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_host/src/session_bindings.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import 'support/real_stack_app.dart';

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
