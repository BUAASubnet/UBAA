import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/command.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_bindings/src/rust/frb_generated.dart' show RustLibApi;
import 'package:ubaa_platform/shared_accounts.dart';

import '../../../../ubaa_platform/test/support/shared_account_worker.dart'
    show syntheticWindowsMaterials;
import '../../../../ubaa_platform/test/support/test_tmp.dart';
import '../../support/bridge/fixtures.dart'
    show currentBridgeContractVersion, FixtureBridgeAccountScope;

class FakeBridgeOpaque {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Scope extends FakeBridgeOpaque implements BridgeSharedAccount {
  @override
  void dispose() {}
}

class _Cache extends FakeBridgeOpaque implements BridgeOfflineCache {
  @override
  Future<void> close() async {}
}

class _Agenda extends FakeBridgeOpaque implements BridgeAgendaStore {
  @override
  void dispose() {}
}

class _Control extends FakeBridgeOpaque
    implements BridgeRequiredRecoveryControl {
  @override
  void cancel() {}
  @override
  void dispose() {}
}

class FakeCommandApi extends FakeBridgeOpaque implements RustLibApi {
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

class FakeCommandIo implements CommandIO {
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

class FakeCommandDelivery extends FakeBridgeOpaque
    implements BridgeCommandDelivery {
  FakeCommandDelivery(this.label, this.code);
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

class FakeCommandResult extends FakeBridgeOpaque
    implements BridgeCommandResult {
  FakeCommandResult(String label, {int code = 0})
    : delivery = FakeCommandDelivery(label, code);
  final FakeCommandDelivery delivery;
  @override
  Future<BridgeCommandDelivery> deliver() async => delivery;
  @override
  Future<bool> authenticationSucceeded() async => false;
  @override
  Future<BridgeCommandResult> registrationSucceeded() async => this;
  @override
  Future<BridgeCommandResult> recoveryFailed({
    required BridgeCommandFailure failure,
  }) async => FakeCommandResult(failure.name, code: 3);
}

class FakeCommandAttempt extends FakeBridgeOpaque
    implements BridgeCommandAttempt {
  FakeCommandAttempt(this.result, {this.recoveryTarget});
  @override
  BridgeCommandResult result;
  @override
  BridgeRecoveryFeature? recoveryTarget;
  @override
  BridgeConnectionMode? route = BridgeConnectionMode.direct;
}

class FakeCommand extends FakeBridgeOpaque implements BridgeCommand {
  FakeCommand(this.kind, {this.early, this.auth, this.hasTransfer = false});
  final bool hasTransfer;
  @override
  String? transferProgressLine() => hasTransfer ? "正在下载 12 / 120 字节\n" : null;
  final BridgeCommandAuth? auth;
  final BridgeCommandClass kind;
  final FakeCommandResult? early;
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
      FakeCommandResult(
        authentication ? 'authentication' : 'material',
        code: authentication ? 3 : 7,
      );
  @override
  Future<BridgeCommandResult> failure({
    required BridgeCommandFailure failure,
  }) async => FakeCommandResult(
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

class FakeCommandClient extends FakeBridgeOpaque
    with FixtureBridgeAccountScope {
  FakeCommandClient(this.invoke);
  final Future<BridgeCommandAttempt> Function(int attempt) invoke;
  int attempts = 0, recoveries = 0, logins = 0, disposals = 0, logouts = 0;
  final ticketAccounts = <String?>[];
  final recoveryTicketAccounts = <String?>[];
  @override
  int contractVersion() => currentBridgeContractVersion;
  @override
  Future<void> bindSharedAccount({
    required BridgeSharedAccount scope,
    String? expectedDiagnosticsUsername,
  }) async {}
  @override
  Future<void> bindIbuaaTicketKey({String? accountId, Uint8List? key}) async {
    expect(key?.length, 32);
    ticketAccounts.add(accountId);
  }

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
    recoveryTicketAccounts.add(ticketAccounts.lastOrNull);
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
commandRuntimeFixture({bool retain = true}) async {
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
