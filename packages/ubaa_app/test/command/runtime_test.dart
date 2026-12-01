import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/command.dart';
import 'package:ubaa_app/src/contracts/session_recovery.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

import 'runtime/fixtures.dart';

class _LocalCommand extends FakeCommand {
  _LocalCommand() : super(BridgeCommandClass.local);
  @override
  Future<BridgeCommandResult> executeAgenda({
    required BridgeAgendaStore agenda,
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

class _SuccessorClient extends FakeCommandClient {
  _SuccessorClient(super.invoke, {this.beforeSettings});
  final Future<void> Function()? beforeSettings;
  @override
  Future<BridgeRouteSettings> routeSettings() async {
    await beforeSettings?.call();
    return super.routeSettings();
  }

  @override
  Future<BridgeCommandAttempt> executeCachedCommand({
    required BridgeCommand command,
    required String expectedIdentity,
    required BridgeOfflineCache cache,
  }) async {
    if (disposals != 0) throw StateError('已关闭的旧客户端不能执行学校写入');
    return super.executeCachedCommand(
      command: command,
      expectedIdentity: expectedIdentity,
      cache: cache,
    );
  }
}

class _WaitingRecoveryClient extends FakeCommandClient {
  _WaitingRecoveryClient()
    : super(
        (_) async => FakeCommandAttempt(
          FakeCommandResult('expired', code: 3),
          recoveryTarget: BridgeRecoveryFeature.user,
        ),
      );
  final entered = Completer<void>();
  final release = Completer<BridgeRequiredSession>();
  final finished = Completer<void>();
  @override
  Future<BridgeRequiredSession> recoverRequiredSessionControlled({
    required BridgeRecoveryFeature feature,
    required BridgeRequiredRecoveryControl control,
  }) async {
    recoveries++;
    entered.complete();
    try {
      return await release.future;
    } finally {
      finished.complete();
    }
  }
}

void main() {
  final api = FakeCommandApi();
  setUpAll(() => RustLib.initMock(api: api));
  setUp(() => api.timeouts.clear());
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
      expect(client.recoveries, 0);
      expect(jsonDecode(utf8.decode(io.out)), {'result': 'sync-unverified'});
    } finally {
      await fixture.root.delete(recursive: true);
    }
  });
  test('同账号外部恢复继任后学校操作只使用当前客户端一次', () async {
    final fixture = await commandRuntimeFixture();
    final previous = (await fixture.accounts.capture())!;
    final old = _SuccessorClient(
      (_) async => FakeCommandAttempt(FakeCommandResult('old')),
      beforeSettings: () async {
        await fixture.accounts.refreshIfCurrent(previous);
      },
    );
    final fresh = _SuccessorClient(
      (_) async => FakeCommandAttempt(FakeCommandResult('fresh')),
    );
    final io = FakeCommandIo();
    var opens = 0;
    try {
      final runtime = CommandRuntime(
        io: io,
        parse: ({required argv, required remainingMillis}) =>
            FakeCommand(BridgeCommandClass.schoolWrite),
        openMaterials: (_) async => fixture.environment,
        openClient: ({required configDir}) async => ++opens == 1 ? old : fresh,
      );
      expect(await runtime.run(['ubaa-cli', 'signin', 'perform']), 0);
      expect(opens, 2);
      expect(old.disposals, 1);
      expect(old.attempts, 0);
      expect(fresh.recoveries, 1);
      expect(fresh.attempts, 1);
      expect(fresh.disposals, 1);
      expect(utf8.decode(io.out), contains('fresh'));
    } finally {
      await fixture.root.delete(recursive: true);
    }
  });
  for (final (kind, label) in [
    (BridgeCommandClass.readonly, '只读'),
    (BridgeCommandClass.schoolWrite, '学校写入'),
  ]) {
    for (final (reason, expire) in [
      (RecoveryStopReason.cancelled, false),
      (RecoveryStopReason.deadline, false),
      (RecoveryStopReason.superseded, false),
      (RecoveryStopReason.deadline, true),
    ]) {
      test(
        '$label恢复按${expire ? '总期限' : '停止原因'}返回 ${reason.name} 且不重跑业务',
        () async {
          final fixture = await commandRuntimeFixture();
          final client = _WaitingRecoveryClient();
          final io = FakeCommandIo();
          final runtime = CommandRuntime(
            io: io,
            parse: ({required argv, required remainingMillis}) =>
                FakeCommand(kind),
            openMaterials: (_) async => fixture.environment,
            openClient: ({required configDir}) async => client,
          );
          try {
            final done = runtime.run(
              kind == BridgeCommandClass.readonly
                  ? ['ubaa-cli', 'user', 'show']
                  : ['ubaa-cli', 'signin', 'perform'],
              budget: const Duration(seconds: 5),
            );
            await client.entered.future;
            if (expire) {
              runtime.expire();
            } else if (reason == RecoveryStopReason.cancelled) {
              runtime.cancel();
              runtime.expire();
            } else {
              client.release.completeError(RecoveryInterrupted(reason));
            }
            expect(
              await done,
              reason == RecoveryStopReason.cancelled
                  ? 7
                  : reason == RecoveryStopReason.deadline
                  ? 5
                  : 3,
            );
            expect(
              client.attempts,
              kind == BridgeCommandClass.readonly ? 1 : 0,
            );
            expect(client.recoveries, 1);
            expect(utf8.decode(io.out), isNot(contains('expired')));
          } finally {
            if (!client.release.isCompleted)
              client.release.complete(
                const BridgeRequiredSession(
                  route: BridgeConnectionMode.direct,
                  profile: BridgeUserProfile(username: 'synthetic-a'),
                ),
              );
            await client.finished.future;
            await fixture.root.delete(recursive: true);
          }
        },
      );
    }
  }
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

  test('恢复控制只收到命令总期限内的剩余预算', () async {
    final fixture = await commandRuntimeFixture();
    var elapsed = Duration.zero;
    final client = FakeCommandClient((attempt) async {
      if (attempt == 1) {
        elapsed = const Duration(seconds: 20);
        return FakeCommandAttempt(
          FakeCommandResult('expired', code: 3),
          recoveryTarget: BridgeRecoveryFeature.user,
        );
      }
      return FakeCommandAttempt(FakeCommandResult('recovered'));
    });
    final runtime = CommandRuntime(
      io: FakeCommandIo(),
      monotonicNow: () => elapsed,
      parse: ({required argv, required remainingMillis}) =>
          FakeCommand(BridgeCommandClass.readonly),
      openMaterials: (_) async => fixture.environment,
      openClient: ({required configDir}) async => client,
    );
    expect(
      await runtime.run([
        'ubaa-cli',
        'user',
        'show',
      ], budget: const Duration(seconds: 30)),
      0,
    );
    expect(client.attempts, 2);
    expect(client.recoveries, 1);
    expect(api.timeouts.single, inInclusiveRange(1, 10000));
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
  test('只读过期恢复后只重跑一次完整命令且只交付最终结果', () async {
    final fixture = await commandRuntimeFixture();
    final io = FakeCommandIo();
    final command = FakeCommand(BridgeCommandClass.readonly);
    final old = FakeCommandResult('old', code: 3);
    final fresh = FakeCommandResult('fresh');
    final client = FakeCommandClient(
      (attempt) async => attempt == 1
          ? FakeCommandAttempt(old, recoveryTarget: BridgeRecoveryFeature.user)
          : FakeCommandAttempt(fresh),
    );
    try {
      final runtime = CommandRuntime(
        io: io,
        parse: ({required argv, required remainingMillis}) => command,
        openMaterials: (_) async => fixture.environment,
        openClient: ({required configDir}) async => client,
      );
      expect(
        await runtime.run([
          'ubaa-cli',
          'user',
          'show',
        ], budget: const Duration(seconds: 5)),
        0,
      );
      expect(api.timeouts, isNotEmpty);
      expect(api.timeouts.every((v) => v > 0 && v <= 5000), true);
      expect(client.attempts, 2);
      expect(client.recoveries, 1);
      expect(client.ticketAccounts, isNotEmpty);
      expect(client.ticketAccounts, everyElement('synthetic-a'));
      expect(client.recoveryTicketAccounts, ['synthetic-a']);
      expect(old.delivery.reads, 0);
      expect(utf8.decode(io.out), contains('fresh'));
      expect(client.logouts, 0);
      expect(client.disposals, 1);
    } finally {
      await fixture.root.delete(recursive: true);
    }
  });
  test('学校写入仅在准备资格前恢复，失败后不恢复或重放', () async {
    final fixture = await commandRuntimeFixture();
    final io = FakeCommandIo();
    final command = FakeCommand(BridgeCommandClass.schoolWrite);
    late FakeCommandClient client;
    client = FakeCommandClient((_) async {
      expect(client.recoveries, 1, reason: '学校写资格准备前需要同账号会话恢复');
      return FakeCommandAttempt(
        FakeCommandResult('outcome_unknown', code: 5),
        recoveryTarget: BridgeRecoveryFeature.signin,
      );
    });
    try {
      final runtime = CommandRuntime(
        io: io,
        parse: ({required argv, required remainingMillis}) => command,
        openMaterials: (_) async => fixture.environment,
        openClient: ({required configDir}) async => client,
      );
      expect(await runtime.run(['ubaa-cli', 'signin', 'perform']), 5);
      expect(client.attempts, 1);
      expect(client.recoveries, 1);
      expect(client.logouts, 0);
    } finally {
      await fixture.root.delete(recursive: true);
    }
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
      expect(client.recoveries, 0);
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
        final running = runtime.run([
          'ubaa-cli',
          'bhpan',
          'download',
        ], budget: const Duration(milliseconds: 850));
        await io.progressWritten.future.timeout(const Duration(seconds: 3));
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
