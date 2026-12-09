import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/command.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

import 'runtime/fixtures.dart';

class _LocalCommand extends FakeCommand {
  _LocalCommand() : super(BridgeCommandClass.local);
  @override
  Future<BridgeCommandResult> executeAgenda({
    required BridgeAgendaStore agenda,
    BridgeClient? client,
    required BridgeSharedAccount scope,
  }) async => FakeCommandResult('local');
}

class _WaitingInputCommand extends FakeCommand {
  _WaitingInputCommand() : super(BridgeCommandClass.early);

  final waiting = Completer<BridgeCommandInput>();

  @override
  Future<BridgeCommandInput> inputRequest({
    required List<int> input,
    required bool eof,
  }) => waiting.future;
}

class _SyncCommand extends FakeCommand {
  _SyncCommand() : super(BridgeCommandClass.schoolWrite);
  int calls = 0;
  @override
  BridgeCommandRequirements requirements() => const BridgeCommandRequirements(
    class_: BridgeCommandClass.schoolWrite,
    schoolCache: false,
    agendaSync: true,
    hasTransfer: false,
  );
  @override
  Future<BridgeCommandResult> executeAgendaSync({
    required BridgeClient client,
    required BridgeAgendaStore agenda,
    required BridgeSharedAccount scope,
    required String configDir,
  }) async {
    calls++;
    return FakeCommandResult('sync-unverified', code: 6);
  }
}

class _BodyCommand extends FakeCommand {
  _BodyCommand()
    : super(BridgeCommandClass.early, early: FakeCommandResult('prepared'));
  @override
  Future<BridgeCommandInput> inputRequest({
    required List<int> input,
    required bool eof,
  }) async => BridgeCommandInput(
    kind: eof ? BridgeCommandInputKind.ready : BridgeCommandInputKind.body,
    prompt: '',
  );
}

class _NativeBodyIO extends FakeCommandIo {
  final bytes = Uint8List.fromList([123, 125]).asUnmodifiableView();
  @override
  Future<List<int>> readBody() async => bytes;
}

void main() {
  final api = FakeCommandApi();
  setUpAll(() => RustLib.initMock(api: api));
  for (final hangs in [false, true]) {
    test(hangs ? '统计挂起在退出预算内结束' : '统计拒绝不改已交付的业务结果', () async {
      final fixture = await commandRuntimeFixture();
      final io = FakeCommandIo();
      final command = FakeCommand(BridgeCommandClass.readonly);
      final result = FakeCommandResult('business-result');
      final client = FakeCommandClient((_) async => FakeCommandAttempt(result));
      final pending = Completer<void>();
      final observations = <(String?, Duration, bool, List<int>)>[];
      try {
        final runtime = CommandRuntime(
          io: io,
          parse: ({required argv, required remainingMillis}) => command,
          openMaterials: (_) async => fixture.environment,
          openClient: ({required configDir}) async => client,
          uploadAppService: (context) async {
            observations.add((
              context.directory,
              context.budget,
              result.delivery.acknowledged,
              List.of(io.out),
            ));
            if (hangs) return pending.future;
            throw StateError('合成统计失败');
          },
        );
        expect(
          await runtime
              .run(['ubaa-cli', 'user', 'show'])
              .timeout(const Duration(seconds: 3)),
          0,
        );
        final (directory, remaining, acknowledged, output) =
            observations.single;
        expect(directory, fixture.environment.directory);
        expect(acknowledged, true);
        expect(jsonDecode(utf8.decode(output)), {'result': 'business-result'});
        expect(remaining, greaterThan(Duration.zero));
        expect(remaining, lessThanOrEqualTo(const Duration(seconds: 2)));
        expect(io.err, isEmpty);
      } finally {
        if (!pending.isCompleted) pending.complete();
        await fixture.root.delete(recursive: true);
      }
    });
  }
  test('日程同步使用独立一次作业，未验证保持失败且不进入认证恢复或普通命令重跑', () async {
    final fixture = await commandRuntimeFixture();
    final client = FakeCommandClient(
      (_) async => throw StateError('日程同步不能进入普通命令尝试'),
    );
    final command = _SyncCommand();
    final io = FakeCommandIo();
    try {
      final runtime = CommandRuntime(
        io: io,
        parse: ({required argv, required remainingMillis}) => command,
        openMaterials: (_) async => fixture.environment,
        openClient: ({required configDir}) async => client,
      );
      expect(
        await runtime.run(['ubaa-cli', 'agenda', 'sync', '--confirm-write']),
        6,
      );
      expect(command.calls, 1);
      expect(client.attempts, 0);
      expect(jsonDecode(utf8.decode(io.out)), {'result': 'sync-unverified'});
    } finally {
      await fixture.root.delete(recursive: true);
    }
  });
  test('help 直接交付且不初始化材料或网络客户端', () async {
    final command = FakeCommand(
      BridgeCommandClass.early,
      early: FakeCommandResult('help'),
    );
    final io = FakeCommandIo();
    final runtime = CommandRuntime(
      io: io,
      parse: ({required argv, required remainingMillis}) => command,
      openMaterials: (_) => throw StateError('不得初始化材料'),
      openClient: ({required configDir}) => throw StateError('不得创建网络客户端'),
    );
    expect(await runtime.run(['ubaa-cli', '--help']), 0);
    expect(utf8.decode(io.out), contains('help'));
  });
  for (final millis in [119999, 120000, 120001]) {
    testWidgets('命令等待输入使用同一个总期限，预算为 $millis 毫秒', (tester) async {
      final command = _WaitingInputCommand();
      final expected = millis > 120000 ? 120000 : millis;
      final runtime = CommandRuntime(
        io: FakeCommandIo(),
        monotonicNow: () => Duration.zero,
        parse: ({required argv, required remainingMillis}) {
          expect(remainingMillis, expected);
          return command;
        },
        openMaterials: (_) => throw StateError('不得初始化材料'),
      );
      final done = runtime.run([
        'ubaa-cli',
        '--help',
      ], budget: Duration(milliseconds: millis));
      try {
        await tester.pump(Duration(milliseconds: expected - 1));
        expect(command.cancellations, 0);
        await tester.pump(const Duration(milliseconds: 1));
        expect(command.cancellations, 1);
      } finally {
        runtime.expire();
        expect(await done, 5);
      }
    });
  }
  testWidgets('解析耗时从同一起点扣除输入等待预算', (tester) async {
    final command = _WaitingInputCommand();
    var parseTime = Duration.zero;
    final epoch = tester.binding.clock.now();
    final runtime = CommandRuntime(
      io: FakeCommandIo(),
      monotonicNow: () =>
          tester.binding.clock.now().difference(epoch) + parseTime,
      parse: ({required argv, required remainingMillis}) {
        expect(remainingMillis, 1000);
        parseTime = const Duration(milliseconds: 600);
        return command;
      },
      openMaterials: (_) => throw StateError('不得初始化材料'),
    );
    final done = runtime.run([
      'ubaa-cli',
      '--help',
    ], budget: const Duration(seconds: 1));
    try {
      await tester.pump(const Duration(milliseconds: 399));
      expect(command.cancellations, 0);
      await tester.pump(const Duration(milliseconds: 1));
      expect(command.cancellations, 1);
    } finally {
      runtime.expire();
      expect(await done, 5);
    }
  });

  test('确认命令输出后只用总期限内的剩余预算收尾', () async {
    final io = FakeCommandIo()..stdoutGate = Completer<void>();
    final result = FakeCommandResult('help');
    var elapsed = Duration.zero;
    final budgets = <Duration>[];
    final runtime = CommandRuntime(
      io: io,
      monotonicNow: () => elapsed,
      parse: ({required argv, required remainingMillis}) =>
          FakeCommand(BridgeCommandClass.early, early: result),
      openMaterials: (_) => throw StateError('不得初始化材料'),
      uploadAppService: (context) async {
        expect(result.delivery.acknowledged, true);
        budgets.add(context.budget);
      },
    );
    final done = runtime.run([
      'ubaa-cli',
      '--help',
    ], budget: const Duration(seconds: 5));
    await io.stdoutWritten.future;
    elapsed = const Duration(milliseconds: 4400);
    io.stdoutGate!.complete();
    expect(await done, 0);
    expect(budgets, [const Duration(milliseconds: 600)]);
  });

  test('语义无效命令的早期结果不会访问注入的材料 factory', () async {
    final command = FakeCommand(
      BridgeCommandClass.local,
      early: FakeCommandResult('invalid_input', code: 2),
    );
    final runtime = CommandRuntime(
      io: FakeCommandIo(),
      parse: ({required argv, required remainingMillis}) => command,
      openMaterials: (_) => throw StateError('材料 factory 被调用'),
    );
    expect(
      await runtime.run(['ubaa-cli', '--json', 'agenda', 'export', '--stdout']),
      2,
    );
  });
  test('原生通道的只读字节视图可准备并清理本进程输入副本', () async {
    final command = _BodyCommand();
    final io = _NativeBodyIO();
    final runtime = CommandRuntime(
      io: io,
      parse: ({required argv, required remainingMillis}) => command,
      openMaterials: (_) => throw StateError('无效输入不得初始化材料'),
    );
    expect(await runtime.run(['ubaa-cli', 'agenda', 'create']), 0);
    expect(io.bytes, [123, 125]);
  });
  test('另一消费者切号后拒绝迟到正文且不把旧任务续到新账号', () async {
    final fixture = await commandRuntimeFixture();
    final io = FakeCommandIo();
    final command = FakeCommand(BridgeCommandClass.readonly);
    final old = FakeCommandResult('private-a');
    final client = FakeCommandClient((_) async {
      await fixture.accounts.retain('synthetic-b', retainSession: true);
      return FakeCommandAttempt(old);
    });
    try {
      final runtime = CommandRuntime(
        io: io,
        parse: ({required argv, required remainingMillis}) => command,
        openMaterials: (_) async => fixture.environment,
        openClient: ({required configDir}) async => client,
      );
      expect(await runtime.run(['ubaa-cli', 'user', 'show']), 3);
      expect(old.delivery.reads, 0);
      expect(utf8.decode(io.out), isNot(contains('private-a')));
      expect(client.attempts, 1);
    } finally {
      await fixture.root.delete(recursive: true);
    }
  });
  test('恢复许可关闭后新消费者仍可离线使用同账号本机日程', () async {
    final fixture = await commandRuntimeFixture();
    await fixture.accounts.revokeIfCurrent((await fixture.accounts.capture())!);
    final command = _LocalCommand();
    try {
      final runtime = CommandRuntime(
        io: FakeCommandIo(),
        parse: ({required argv, required remainingMillis}) => command,
        openMaterials: (_) async => fixture.environment,
        openClient: ({required configDir}) => throw StateError('本机命令不得创建学校客户端'),
      );
      expect(await runtime.run(['ubaa-cli', 'agenda', 'unsynced']), 0);
    } finally {
      await fixture.root.delete(recursive: true);
    }
  });
  test('断管使交付失败且不追加错误正文或重跑业务', () async {
    final fixture = await commandRuntimeFixture();
    final io = FakeCommandIo()..failOutput = true;
    final command = FakeCommand(BridgeCommandClass.readonly);
    final result = FakeCommandResult('single-result');
    final client = FakeCommandClient((_) async => FakeCommandAttempt(result));
    try {
      final runtime = CommandRuntime(
        io: io,
        parse: ({required argv, required remainingMillis}) => command,
        openMaterials: (_) async => fixture.environment,
        openClient: ({required configDir}) async => client,
      );
      expect(await runtime.run(['ubaa-cli', 'user', 'show']), 7);
      expect(client.attempts, 1);
      expect(result.delivery.failed, true);
      expect(result.delivery.acknowledged, false);
      expect(command.cancellations, greaterThan(0));
    } finally {
      await fixture.root.delete(recursive: true);
    }
  });
  test('传输进度只写stderr且正文仍只交付一次JSON', () async {
    final fixture = await commandRuntimeFixture();
    final io = FakeCommandIo();
    final command = FakeCommand(BridgeCommandClass.readonly, hasTransfer: true);
    final gate = Completer<BridgeCommandAttempt>();
    final client = FakeCommandClient((_) => gate.future);
    try {
      final runtime = CommandRuntime(
        io: io,
        parse: ({required argv, required remainingMillis}) => command,
        openMaterials: (_) async => fixture.environment,
        openClient: ({required configDir}) async => client,
      );
      final running = runtime.run([
        'ubaa-cli',
        'bhpan',
        'download',
      ], budget: const Duration(seconds: 5));
      await io.progressWritten.future.timeout(const Duration(seconds: 3));
      gate.complete(FakeCommandAttempt(FakeCommandResult('downloaded')));
      expect(await running, 0);
      expect(jsonDecode(utf8.decode(io.out)), {'result': 'downloaded'});
      expect(utf8.decode(io.err), contains('正在下载'));
      expect(client.attempts, 1);
    } finally {
      await fixture.root.delete(recursive: true);
    }
  });
  for (final deadline in [true, false]) {
    test(deadline ? 'stdout 背压结束后仍保留总期限退出码' : 'stdout 背压期间用户取消仍退出 7', () async {
      final fixture = await commandRuntimeFixture();
      final io = FakeCommandIo()..stdoutGate = Completer<void>();
      final command = FakeCommand(
        BridgeCommandClass.readonly,
        hasTransfer: true,
      );
      final result = FakeCommandResult('downloaded');
      result.delivery.outputStopped = () => command.cancellations > 0;
      final client = FakeCommandClient((_) async => FakeCommandAttempt(result));
      try {
        final runtime = CommandRuntime(
          io: io,
          parse: ({required argv, required remainingMillis}) => command,
          openMaterials: (_) async => fixture.environment,
          openClient: ({required configDir}) async => client,
        );
        final running = runtime.run([
          'ubaa-cli',
          'bhpan',
          'download',
        ], budget: const Duration(seconds: 5));
        await io.stdoutWritten.future.timeout(const Duration(seconds: 3));
        if (deadline) {
          runtime.expire();
        } else {
          runtime.cancel();
        }
        io.stdoutGate!.complete();
        expect(await running, deadline ? 5 : 7);
        expect(result.delivery.failed, true);
        expect(jsonDecode(utf8.decode(io.out)), {'result': 'downloaded'});
        expect(client.attempts, 1);
      } finally {
        await fixture.root.delete(recursive: true);
      }
    });
  }
  for (final deadline in [false, true]) {
    test(deadline ? '进度输出等待不延长期限并保留超时退出码' : '进度stderr断管取消同一命令且不重跑', () async {
      final fixture = await commandRuntimeFixture();
      final io = FakeCommandIo()..failProgress = !deadline;
      if (deadline) io.progressGate = Completer<void>();
      final command = FakeCommand(
        BridgeCommandClass.readonly,
        hasTransfer: true,
      );
      final gate = Completer<BridgeCommandAttempt>();
      final client = FakeCommandClient((_) => gate.future);
      try {
        final runtime = CommandRuntime(
          io: io,
          parse: ({required argv, required remainingMillis}) => command,
          openMaterials: (_) async => fixture.environment,
          openClient: ({required configDir}) async => client,
        );
        final running = runtime.run(
          ['ubaa-cli', 'bhpan', 'download'],
          budget: deadline
              ? const Duration(seconds: 2)
              : const Duration(seconds: 5),
        );
        await io.progressWritten.future.timeout(const Duration(seconds: 5));
        expect(await running, deadline ? 5 : 7);
        expect(command.cancellations, greaterThan(0));
        expect(client.attempts, 1);
        gate.complete(FakeCommandAttempt(FakeCommandResult('late')));
        io.progressGate?.complete();
        await Future<void>.delayed(Duration.zero);
        expect(utf8.decode(io.out), isNot(contains('late')));
      } finally {
        await fixture.root.delete(recursive: true);
      }
    });
  }
}
