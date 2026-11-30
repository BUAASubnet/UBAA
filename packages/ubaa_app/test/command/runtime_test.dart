import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/command.dart';
import 'package:ubaa_app/src/contracts/session_recovery.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_bindings/src/rust/frb_generated.dart' show RustLibApi;
import 'package:ubaa_platform/shared_accounts.dart';
import '../../../ubaa_platform/test/support/test_tmp.dart';
import '../../../ubaa_platform/test/support/shared_account_worker.dart'
    show syntheticWindowsMaterials;
import '../support/bridge/fixtures.dart' show currentBridgeContractVersion;

class _Opaque {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Scope extends _Opaque implements BridgeSharedAccount {}

class _Cache extends _Opaque implements BridgeOfflineCache {
  @override
  Future<void> close() async {}
}

class _Agenda extends _Opaque implements BridgeAgendaStore {
  @override
  void dispose() {}
}

class _Control extends _Opaque implements BridgeRequiredRecoveryControl {
  @override
  void cancel() {}
  @override
  void dispose() {}
}

class _Api extends _Opaque implements RustLibApi {
  final timeouts = <int>[];
  @override
  dynamic noSuchMethod(Invocation invocation) {
    final name = invocation.memberName.toString();
    if (name.contains('BridgeSharedAccountCapture'))
      return Future<BridgeSharedAccount>.value(_Scope());
    if (name.contains('BridgeAgendaStoreOpenShared'))
      return Future<BridgeAgendaStore>.value(_Agenda());
    if (name.contains('BridgeOfflineCacheOpenShared'))
      return Future<BridgeOfflineCache>.value(_Cache());
    if (name.contains('BridgeRequiredRecoveryControlNew')) {
      timeouts.add(invocation.namedArguments[#timeoutMillis] as int);
      return _Control();
    }
    return super.noSuchMethod(invocation);
  }
}

class _IO implements CommandIO {
  @override
  Future<void> configure({required bool local}) async {}
  final out = <int>[];
  final err = <int>[];
  bool failOutput = false, failProgress = false;
  Completer<void>? progressGate;
  Completer<void>? stdoutGate;
  final stdoutWritten = Completer<void>();
  final progressWritten = Completer<void>();
  @override
  Future<List<int>?> readLine({required bool secret}) =>
      throw StateError('此命令不得读取 stdin');
  @override
  Future<List<int>> readBody() => throw StateError('此命令不得读取 stdin');
  @override
  Future<void> writeStdout(List<int> bytes) async {
    if (failOutput) throw const FileSystemException('合成断管');
    if (!stdoutWritten.isCompleted) stdoutWritten.complete();
    if (stdoutGate != null) await stdoutGate!.future;
    out.addAll(bytes);
  }

  @override
  Future<void> writeStderr(List<int> bytes) async {
    if (!progressWritten.isCompleted) progressWritten.complete();
    if (failProgress) throw const FileSystemException('合成进度断管');
    if (progressGate != null) await progressGate!.future;
    err.addAll(bytes);
  }
}

class _Delivery extends _Opaque implements BridgeCommandDelivery {
  _Delivery(this.label, this.code);
  final String label;
  final int code;
  int reads = 0;
  bool acknowledged = false;
  bool failed = false;
  bool Function()? outputStopped;
  @override
  Future<Uint8List?> nextStdout() async {
    if (outputStopped?.call() == true) throw StateError('输出队列已停止');
    return reads++ == 0
        ? Uint8List.fromList(utf8.encode(jsonEncode({'result': label})))
        : null;
  }

  @override
  Future<Uint8List?> nextStderr() async => null;
  @override
  Future<void> acknowledgeStdout() async {
    acknowledged = true;
  }

  @override
  Future<void> acknowledgeStderr() async {}
  @override
  Future<void> fail() async {
    failed = true;
  }

  @override
  Future<int> finish() async {
    if (!acknowledged) throw StateError('未经写入确认');
    return code;
  }
}

class _Result extends _Opaque implements BridgeCommandResult {
  _Result(String label, {int code = 0}) : delivery = _Delivery(label, code);
  final _Delivery delivery;
  @override
  Future<BridgeCommandDelivery> deliver() async => delivery;
  @override
  Future<bool> authenticationSucceeded() async => false;
  @override
  Future<BridgeCommandResult> recoveryFailed({
    required BridgeCommandFailure failure,
  }) async => _Result(failure.name, code: 3);
}

class _Attempt extends _Opaque implements BridgeCommandAttempt {
  _Attempt(this.result, {this.recoveryTarget});
  @override
  BridgeCommandResult result;
  @override
  BridgeRecoveryFeature? recoveryTarget;
  @override
  BridgeConnectionMode? route = BridgeConnectionMode.direct;
}

class _Command extends _Opaque implements BridgeCommand {
  _Command(this.kind, {this.early, this.auth, this.hasTransfer = false});
  final bool hasTransfer;
  @override
  String? transferProgressLine() => hasTransfer ? "正在下载 12 / 120 字节\n" : null;
  final BridgeCommandAuth? auth;
  final BridgeCommandClass kind;
  final _Result? early;
  int cancellations = 0;
  @override
  BridgeCommandRequirements requirements() => BridgeCommandRequirements(
    hasTransfer: hasTransfer,
    class_: kind,
    auth: auth,
    schoolCache: false,
    agendaSync: false,
    recoveryTarget: kind == BridgeCommandClass.schoolWrite
        ? BridgeRecoveryFeature.signin
        : null,
  );
  @override
  Future<BridgeCommandInput> inputRequest({
    required List<int> input,
    required bool eof,
  }) async =>
      const BridgeCommandInput(kind: BridgeCommandInputKind.ready, prompt: '');
  @override
  Future<void> prepare({required List<int> input}) async {}
  @override
  Future<BridgeCommandResult?> earlyResult() async => early;
  @override
  Future<BridgeCommandResult> fail({required bool authentication}) async =>
      _Result(
        authentication ? 'authentication' : 'material',
        code: authentication ? 3 : 7,
      );
  @override
  Future<BridgeCommandResult> failure({
    required BridgeCommandFailure failure,
  }) async => _Result(
    failure.name,
    code: switch (failure) {
      BridgeCommandFailure.timeout => 5,
      BridgeCommandFailure.authentication => 3,
      _ => 7,
    },
  );
  @override
  void cancel() {
    cancellations++;
  }
}

class _LocalCommand extends _Command {
  _LocalCommand() : super(BridgeCommandClass.local);
  @override
  Future<BridgeCommandResult> executeAgenda({
    required BridgeAgendaStore agenda,
    required BridgeSharedAccount scope,
  }) async => _Result('local');
}

class _WaitingInputCommand extends _Command {
  _WaitingInputCommand() : super(BridgeCommandClass.early);

  final waiting = Completer<BridgeCommandInput>();

  @override
  Future<BridgeCommandInput> inputRequest({
    required List<int> input,
    required bool eof,
  }) => waiting.future;
}

class _SyncCommand extends _Command {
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
    return _Result('sync-unverified', code: 6);
  }
}

class _BodyCommand extends _Command {
  _BodyCommand() : super(BridgeCommandClass.early, early: _Result('prepared'));
  @override
  Future<BridgeCommandInput> inputRequest({
    required List<int> input,
    required bool eof,
  }) async => BridgeCommandInput(
    kind: eof ? BridgeCommandInputKind.ready : BridgeCommandInputKind.body,
    prompt: '',
  );
}

class _NativeBodyIO extends _IO {
  final bytes = Uint8List.fromList([123, 125]).asUnmodifiableView();
  @override
  Future<List<int>> readBody() async => bytes;
}

class _Client extends _Opaque implements BridgeClient {
  _Client(this.invoke);
  final Future<BridgeCommandAttempt> Function(int attempt) invoke;
  int attempts = 0, recoveries = 0, logins = 0, disposals = 0, logouts = 0;
  @override
  int contractVersion() => currentBridgeContractVersion;
  @override
  Future<void> bindSharedAccount({
    required BridgeSharedAccount scope,
    String? expectedDiagnosticsUsername,
  }) async {}
  @override
  Future<BridgeCommandAttempt> executeCommand({
    required BridgeCommand command,
    String? expectedIdentity,
  }) => invoke(++attempts);
  @override
  Future<BridgeCommandAttempt> executeCachedCommand({
    required BridgeCommand command,
    required String expectedIdentity,
    required BridgeOfflineCache cache,
  }) => invoke(++attempts);
  @override
  Future<BridgeCommandAttempt> executeCommandLogout({
    required BridgeCommand command,
    required BridgeSharedAccount scope,
  }) => invoke(++attempts);
  @override
  Future<BridgeRouteSettings> routeSettings() async =>
      const BridgeRouteSettings(
        defaultPolicy: BridgeRoutePolicy.direct,
        activeRoutes: [BridgeConnectionMode.direct],
      );
  @override
  Future<BridgeRequiredSession> recoverRequiredSessionControlled({
    required BridgeRecoveryFeature feature,
    required BridgeRequiredRecoveryControl control,
  }) async {
    recoveries++;
    return const BridgeRequiredSession(
      route: BridgeConnectionMode.direct,
      profile: BridgeUserProfile(username: 'synthetic-a'),
    );
  }

  @override
  Future<void> dispose() async {
    disposals++;
  }

  @override
  Future<void> logout() async {
    logouts++;
    throw StateError('普通关闭不得退出');
  }
}

Future<
  ({
    Directory root,
    CommandMaterials environment,
    SecureLocalAccountStore accounts,
  })
>
_fixture({bool retain = true}) async {
  final root = createTestTempDirectory('ubaa_app_command_runtime');
  addTearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });
  final materials = SecureMaterialStore(
    transport: syntheticWindowsMaterials(root),
    coordinator: MaterialCoordinator(directory: Directory('${root.path}/lock')),
  );
  await materials.probe();
  final accounts = SecureLocalAccountStore(materials);
  if (retain) await accounts.retain('synthetic-a', retainSession: true);
  return (
    root: root,
    environment: CommandMaterials(directory: root.path, materials: materials),
    accounts: accounts,
  );
}

class _SuccessorClient extends _Client {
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

class _WaitingRecoveryClient extends _Client {
  _WaitingRecoveryClient()
    : super(
        (_) async => _Attempt(
          _Result('expired', code: 3),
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
  final api = _Api();
  setUpAll(() => RustLib.initMock(api: api));
  setUp(() => api.timeouts.clear());
  for (final hangs in [false, true]) {
    test(hangs ? '统计挂起在退出预算内结束' : '统计拒绝不改已交付的业务结果', () async {
      final fixture = await _fixture();
      final io = _IO();
      final command = _Command(BridgeCommandClass.readonly);
      final result = _Result('business-result');
      final client = _Client((_) async => _Attempt(result));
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
    final fixture = await _fixture();
    final client = _Client((_) async => throw StateError('日程同步不能进入普通命令尝试'));
    final command = _SyncCommand();
    final io = _IO();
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
    final fixture = await _fixture();
    final previous = (await fixture.accounts.capture())!;
    final old = _SuccessorClient(
      (_) async => _Attempt(_Result('old')),
      beforeSettings: () async {
        await fixture.accounts.refreshIfCurrent(previous);
      },
    );
    final fresh = _SuccessorClient((_) async => _Attempt(_Result('fresh')));
    final io = _IO();
    var opens = 0;
    try {
      final runtime = CommandRuntime(
        io: io,
        parse: ({required argv, required remainingMillis}) =>
            _Command(BridgeCommandClass.schoolWrite),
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
          final fixture = await _fixture();
          final client = _WaitingRecoveryClient();
          final io = _IO();
          final runtime = CommandRuntime(
            io: io,
            parse: ({required argv, required remainingMillis}) =>
                _Command(kind),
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
    final command = _Command(BridgeCommandClass.early, early: _Result('help'));
    final io = _IO();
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
        io: _IO(),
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
      io: _IO(),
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
    final fixture = await _fixture();
    var elapsed = Duration.zero;
    final client = _Client((attempt) async {
      if (attempt == 1) {
        elapsed = const Duration(seconds: 20);
        return _Attempt(
          _Result('expired', code: 3),
          recoveryTarget: BridgeRecoveryFeature.user,
        );
      }
      return _Attempt(_Result('recovered'));
    });
    final runtime = CommandRuntime(
      io: _IO(),
      monotonicNow: () => elapsed,
      parse: ({required argv, required remainingMillis}) =>
          _Command(BridgeCommandClass.readonly),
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
    final io = _IO()..stdoutGate = Completer<void>();
    final result = _Result('help');
    var elapsed = Duration.zero;
    final budgets = <Duration>[];
    final runtime = CommandRuntime(
      io: io,
      monotonicNow: () => elapsed,
      parse: ({required argv, required remainingMillis}) =>
          _Command(BridgeCommandClass.early, early: result),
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
    final command = _Command(
      BridgeCommandClass.local,
      early: _Result('invalid_input', code: 2),
    );
    final runtime = CommandRuntime(
      io: _IO(),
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
    final fixture = await _fixture();
    final io = _IO();
    final command = _Command(BridgeCommandClass.readonly);
    final old = _Result('old', code: 3);
    final fresh = _Result('fresh');
    final client = _Client(
      (attempt) async => attempt == 1
          ? _Attempt(old, recoveryTarget: BridgeRecoveryFeature.user)
          : _Attempt(fresh),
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
      expect(old.delivery.reads, 0);
      expect(utf8.decode(io.out), contains('fresh'));
      expect(client.logouts, 0);
      expect(client.disposals, 1);
    } finally {
      await fixture.root.delete(recursive: true);
    }
  });
  test('学校写入仅在准备资格前恢复，失败后不恢复或重放', () async {
    final fixture = await _fixture();
    final io = _IO();
    final command = _Command(BridgeCommandClass.schoolWrite);
    late _Client client;
    client = _Client((_) async {
      expect(client.recoveries, 1, reason: '学校写资格准备前需要同账号会话恢复');
      return _Attempt(
        _Result('outcome_unknown', code: 5),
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
    final fixture = await _fixture();
    final io = _IO();
    final command = _Command(BridgeCommandClass.readonly);
    final old = _Result('private-a');
    final client = _Client((_) async {
      await fixture.accounts.retain('synthetic-b', retainSession: true);
      return _Attempt(old);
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
    final fixture = await _fixture();
    await fixture.accounts.revokeIfCurrent((await fixture.accounts.capture())!);
    final command = _LocalCommand();
    try {
      final runtime = CommandRuntime(
        io: _IO(),
        parse: ({required argv, required remainingMillis}) => command,
        openMaterials: (_) async => fixture.environment,
        openClient: ({required configDir}) => throw StateError('本机命令不得创建学校客户端'),
      );
      expect(await runtime.run(['ubaa-cli', 'agenda', 'unsynced']), 0);
    } finally {
      await fixture.root.delete(recursive: true);
    }
  });
  test('未登记账号的显式退出创建受限撤销版本并保留成功退出码', () async {
    final fixture = await _fixture(retain: false);
    final io = _IO();
    final command = _Command(
      BridgeCommandClass.explicitAuth,
      auth: BridgeCommandAuth.logout,
    );
    final client = _Client((_) async => _Attempt(_Result('logged_out')));
    try {
      final runtime = CommandRuntime(
        io: io,
        parse: ({required argv, required remainingMillis}) => command,
        openMaterials: (_) async => fixture.environment,
        openClient: ({required configDir}) async => client,
      );
      expect(await runtime.run(['ubaa-cli', 'auth', 'logout']), 0);
      expect(client.attempts, 1);
      expect(client.logouts, 0);
      final state = (await fixture.accounts.capture())!.state;
      expect(state.account, null);
      expect(state.canRestore, false);
    } finally {
      await fixture.root.delete(recursive: true);
    }
  });
  test('断管使交付失败且不追加错误正文或重跑业务', () async {
    final fixture = await _fixture();
    final io = _IO()..failOutput = true;
    final command = _Command(BridgeCommandClass.readonly);
    final result = _Result('single-result');
    final client = _Client((_) async => _Attempt(result));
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
    final fixture = await _fixture();
    final io = _IO();
    final command = _Command(BridgeCommandClass.readonly, hasTransfer: true);
    final gate = Completer<BridgeCommandAttempt>();
    final client = _Client((_) => gate.future);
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
      gate.complete(_Attempt(_Result('downloaded')));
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
      final fixture = await _fixture();
      final io = _IO()..stdoutGate = Completer<void>();
      final command = _Command(BridgeCommandClass.readonly, hasTransfer: true);
      final result = _Result('downloaded');
      result.delivery.outputStopped = () => command.cancellations > 0;
      final client = _Client((_) async => _Attempt(result));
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
      final fixture = await _fixture();
      final io = _IO()..failProgress = !deadline;
      if (deadline) io.progressGate = Completer<void>();
      final command = _Command(BridgeCommandClass.readonly, hasTransfer: true);
      final gate = Completer<BridgeCommandAttempt>();
      final client = _Client((_) => gate.future);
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
        gate.complete(_Attempt(_Result('late')));
        io.progressGate?.complete();
        await Future<void>.delayed(Duration.zero);
        expect(utf8.decode(io.out), isNot(contains('late')));
      } finally {
        await fixture.root.delete(recursive: true);
      }
    });
  }
}
