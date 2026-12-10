import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:ubaa_app/command.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_platform/shared_accounts.dart';

import '../../../../../packages/ubaa_platform/test/support/shared_account_worker.dart'
    show syntheticWindowsMaterials;
import '../../../../../packages/ubaa_platform/test/support/test_tmp.dart';
import '../../support/rust_library.dart';

final class _Input implements CommandIO {
  final output = <int>[];
  final errors = <int>[];
  @override
  Future<void> configure({required bool local}) async {}
  @override
  Future<List<int>?> readLine({required bool secret}) async => [10];
  @override
  Future<List<int>> readBody() => throw StateError('此输入不能读取请求正文');
  @override
  Future<void> writeStdout(List<int> bytes) async => output.addAll(bytes);
  @override
  Future<void> writeStderr(List<int> bytes) async => errors.addAll(bytes);
}

final class _OlderBridge implements BridgeClient {
  _OlderBridge(this.client);
  final BridgeClient client;
  int bindings = 0;
  int versionReads = 0;
  bool disposed = false;

  @override
  int contractVersion() {
    versionReads++;
    expect(client.contractVersion(), greaterThan(87));
    return 87;
  }

  @override
  Future<void> bindSharedAccount({
    required BridgeSharedAccount scope,
    String? expectedDiagnosticsUsername,
  }) async {
    bindings++;
    throw StateError('旧版本不得进入共享绑定');
  }

  @override
  Future<void> dispose() async {
    await client.dispose();
    disposed = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('命令宿主打开日程库时保留版本和锁忙错误', (tester) async {
    await tester.runAsync(() async {
      await initializeRustLibrary();
      final directory = createTestTempDirectory(
        'ubaa_flutter_command_agenda_open',
        fallbackRoot: Directory.systemTemp,
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final materials = SecureMaterialStore(
        transport: syntheticWindowsMaterials(directory),
        coordinator: MaterialCoordinator(
          directory: Directory.fromUri(directory.uri.resolve('coordination/')),
        ),
      );
      await materials.probe();
      final state = await SecureLocalAccountStore(materials)
          .retain('synthetic-command-user', retainSession: false);

      Future<({int exit, Map<String, dynamic> envelope})> list() async {
        final input = _Input();
        // 给 SQLite 锁等待和 CI 调度留出时间，确保测试观察到原生错误。
        final exit =
            await CommandRuntime(
              io: input,
              openMaterials: (_) async => CommandMaterials(
                directory: directory.path,
                materials: materials,
              ),
            ).run([
              'ubaa-cli',
              '--json',
              'agenda',
              'list',
              '--from',
              '2026-12-01',
              '--to',
              '2026-12-02',
            ], budget: const Duration(seconds: 30));
        return (
          exit: exit,
          envelope:
              jsonDecode(utf8.decode(input.output)) as Map<String, dynamic>,
        );
      }

      expect((await list()).exit, 0);
      final db = File.fromUri(
        directory.uri.resolve('agenda/${state.account!.id}.sqlite'),
      );
      if (Platform.isMacOS) {
        final sqlite = await Process.start('/usr/bin/sqlite3', [
          '-batch',
          db.path,
        ]);
        final locked = sqlite.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .firstWhere((line) => line == 'locked');
        try {
          sqlite.stdin.writeln("BEGIN EXCLUSIVE; SELECT 'locked';");
          await sqlite.stdin.flush();
          await locked.timeout(const Duration(seconds: 5));
          final result = await list();
          expect(result.exit, 7);
          expect(result.envelope['error']['code'], 'agenda_busy');
          expect(result.envelope['meta']['accountState'], 'active');
        } finally {
          await sqlite.stdin.close();
          await sqlite.exitCode;
        }
      }
      // SQLite 文件头偏移 60–63 存放大端序 user_version。
      final header = await db.open(mode: FileMode.writeOnlyAppend);
      try {
        await header.setPosition(60);
        await header.writeFrom([0, 0, 0, 99]);
      } finally {
        await header.close();
      }
      final result = await list();
      expect(result.exit, 7);
      expect(result.envelope['error']['code'], 'agenda_unsupported_version');
      expect(result.envelope['meta']['accountState'], 'active');
    });
  });
  testWidgets('命令宿主在共享绑定前拒绝并关闭旧版原生 Bridge', (tester) async {
    await tester.runAsync(() async {
      await initializeRustLibrary();
      final directory = createTestTempDirectory(
        'ubaa_flutter_command_bridge_version',
        fallbackRoot: Directory.systemTemp,
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final materials = SecureMaterialStore(
        transport: syntheticWindowsMaterials(directory),
        coordinator: MaterialCoordinator(
          directory: Directory.fromUri(directory.uri.resolve('coordination/')),
        ),
      );
      await materials.probe();
      await SecureLocalAccountStore(materials)
          .retain('synthetic-command-user', retainSession: true);
      late _OlderBridge older;
      final input = _Input();
      final runtime = CommandRuntime(
        io: input,
        openMaterials: (_) async =>
            CommandMaterials(directory: directory.path, materials: materials),
        openClient: ({required configDir}) async {
          older = _OlderBridge(await BridgeClient.open(configDir: configDir));
          addTearDown(() async {
            if (!older.disposed) await older.client.dispose();
          });
          return older;
        },
      );
      final exit = await runtime.run([
        'ubaa-cli',
        '--json',
        'auth',
        'status',
      ], budget: const Duration(seconds: 10));
      expect(older.bindings, 0);
      expect(older.versionReads, 1);
      expect(older.disposed, isTrue);
      expect(exit, isNot(0));
      expect(utf8.decode(input.errors), contains('命令宿主与原生 Bridge 的合同版本不一致'));
      expect((jsonDecode(utf8.decode(input.output)) as Map)['ok'], false);
    });
  });
  testWidgets('真实命令准备在访问材料和账号前拒绝密码与阳光输入', (tester) async {
    await tester.runAsync(() async {
      await initializeRustLibrary();
      final directory = createTestTempDirectory(
        'ubaa_flutter_command_input',
        fallbackRoot: Directory.systemTemp,
      );
      addTearDown(() => directory.deleteSync(recursive: true));
      final missingPhoto = File.fromUri(
        directory.uri.resolve('missing_photo.jpg'),
      );
      for (final arguments in [
        [
          'ubaa-cli',
          '--json',
          'auth',
          'login',
          '--username',
          'synthetic',
          '--password-stdin',
        ],
        [
          'ubaa-cli',
          '--json',
          'ygdk',
          'submit',
          '--classify-id',
          '1',
          '--item-id',
          '1',
          '--start-time',
          'bad-time',
          '--end-time',
          'bad-time',
          '--photo',
          missingPhoto.path,
          '--confirm-write',
        ],
        [
          'ubaa-cli',
          '--json',
          'ygdk',
          'submit',
          '--classify-id',
          '1',
          '--item-id',
          '1',
          '--start-time',
          '2026-11-05 08:00',
          '--end-time',
          '2026-11-05 09:00',
          '--photo',
          missingPhoto.path,
          '--confirm-write',
        ],
      ]) {
        final input = _Input();
        var materialCalls = 0;
        var clientCalls = 0;
        final runtime = CommandRuntime(
          io: input,
          openMaterials: (_) async {
            materialCalls++;
            throw StateError('此入口禁止访问材料或修改账号代次');
          },
          openClient: ({required configDir}) async {
            clientCalls++;
            throw StateError('此入口禁止创建学校客户端');
          },
        );
        expect(
          await runtime.run(arguments, budget: const Duration(seconds: 10)),
          2,
        );
        expect(materialCalls, 0);
        expect(clientCalls, 0);
        final envelope =
            jsonDecode(utf8.decode(input.output)) as Map<String, dynamic>;
        expect(envelope['ok'], false);
        expect(
          (envelope['error'] as Map<String, dynamic>)['code'],
          'invalid_input',
        );
      }
    });
  });
}
