import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart' show LoginInput, UserSummary;
import 'package:ubaa_platform/shared_accounts.dart';

import '../../bridge/contract_version.dart';
import '../../session/account_lifecycle.dart';

/// 只有实际写入和刷新完成才确认输出块；原生负责停止阻塞的终端操作。
abstract interface class CommandIO {
  Future<void> configure({required bool local});
  Future<List<int>?> readLine({required bool secret});
  Future<List<int>> readBody();
  Future<void> writeStdout(List<int> bytes);
  Future<void> writeStderr(List<int> bytes);
}

final class CommandMaterials {
  CommandMaterials({required this.directory, required this.materials});
  final String directory;
  final SecureMaterialStore materials;
}

/// 已完成的命令交给安装级应用服务的剩余预算与已确认账号。
typedef CommandAppServiceContext = ({
  String? directory,
  Duration budget,
  ({BridgeSharedAccount scope, String expectedUsername})? account,
});

enum _StopReason { deadline, cancelled, closed }

final class _CommandInterrupted implements Exception {
  const _CommandInterrupted(this.reason);
  final _StopReason reason;
}

final class _BridgeIncompatibleException implements Exception {
  const _BridgeIncompatibleException();
}

final class _LocalFailure implements Exception {
  const _LocalFailure(this.failure);
  final BridgeCommandFailure failure;
}

/// 命令只调度既有服务。参数、业务执行、错误信封和最终输出都保留在 Rust。
final class CommandRuntime {
  CommandRuntime({
    required this.io,
    required this.openMaterials,
    this.openClient = BridgeClient.open,
    this.parse = BridgeCommand.parse,
    this.uploadAppService,
    Duration Function()? monotonicNow,
  }) : _monotonicNow = monotonicNow;

  final Duration Function()? _monotonicNow;
  final CommandIO io;

  /// 在业务输出和退出码确定后执行；默认的无宿主运行不打开应用服务。
  final Future<void> Function(CommandAppServiceContext context)?
  uploadAppService;
  final Future<CommandMaterials> Function(String? configured) openMaterials;
  final Future<BridgeClient> Function({required String configDir}) openClient;
  final BridgeCommand Function({
    required List<String> argv,
    required int remainingMillis,
  })
  parse;

  BridgeCommand? _command;
  final _stopped = Completer<void>();
  bool _closed = false;
  bool _deadline = false;
  bool _local = false;
  bool _progressOutputFailed = false;
  static const _appServiceBudget = Duration(seconds: 2);
  Stopwatch? _sinceOutput;

  Future<void> get stopped => _stopped.future;
  int get stoppedExitCode => _deadline && !_local ? 5 : 7;

  void expire() {
    if (_closed || _stopped.isCompleted) return;
    _deadline = true;
    cancel();
  }

  void cancel() {
    if (_closed) return;
    _command?.cancel();
    if (!_stopped.isCompleted) _stopped.complete();
  }

  Future<T> _wait<T>(Future<T> work) => Future.any([
    work,
    _stopped.future.then<T>(
      (_) => throw _CommandInterrupted(
        _deadline ? _StopReason.deadline : _StopReason.cancelled,
      ),
    ),
  ]);

  BridgeCommandFailure _stopFailure(_StopReason reason) => switch (reason) {
    _StopReason.deadline => BridgeCommandFailure.timeout,
    _StopReason.cancelled =>
      _deadline ? BridgeCommandFailure.timeout : BridgeCommandFailure.cancelled,
    _StopReason.closed => BridgeCommandFailure.cancelled,
  };

  static const _maxBudget = Duration(minutes: 2);

  Future<int> run(List<String> argv, {Duration budget = _maxBudget}) async {
    final stopwatch = Stopwatch()..start();
    final now = _monotonicNow ?? () => stopwatch.elapsed;
    final started = now();
    final effectiveBudget = budget > _maxBudget ? _maxBudget : budget;
    final command = parse(
      argv: argv,
      remainingMillis: effectiveBudget.isNegative
          ? 0
          : effectiveBudget.inMilliseconds,
    );
    _command = command;
    Duration remaining() => effectiveBudget - (now() - started);
    final remainingAfterParse = remaining();
    final timer = Timer(remainingAfterParse, expire);
    if (remainingAfterParse <= Duration.zero) expire();
    _CommandBackend? backend;
    String? appServiceDirectory;
    try {
      final requirements = command.requirements();
      appServiceDirectory = requirements.configDirectory;
      _local = requirements.class_ == BridgeCommandClass.local;
      await _wait(io.configure(local: _local));
      await _prepareInput(command);
      final early = await command.earlyResult();
      if (early != null) return await _deliver(early);
      final environment = await _wait(
        openMaterials(requirements.configDirectory),
      );
      appServiceDirectory = environment.directory;
      final accounts = SecureLocalAccountStore(environment.materials);
      if (!environment.materials.isAvailable) {
        return await _deliver(await command.fail(authentication: false));
      }
      final snapshot = await _wait(accounts.capture());
      backend = _CommandBackend(
        environment.directory,
        environment.materials,
        openClient,
        isStopped: () => _closed || _stopped.isCompleted,
      );
      return await _executeWithAccount(
        command,
        requirements,
        backend,
        accounts,
        environment,
        snapshot,
      );
    } on _CommandInterrupted catch (error) {
      return await _deliver(
        await command.failure(failure: _stopFailure(error.reason)),
      );
    } on LocalAccountConflict {
      return await _deliver(await command.fail(authentication: true));
    } on _LocalFailure catch (error) {
      return await _deliver(await command.failure(failure: error.failure));
    } on _BridgeIncompatibleException {
      return await _initializationFailed(command);
    } on BridgeError catch (error) {
      return await _deliver(
        await command.failure(
          failure: error.code == BridgeErrorCode.updateRequired
              ? BridgeCommandFailure.updateRequired
              : BridgeCommandFailure.materialUnavailable,
        ),
      );
    } on BridgeAgendaError catch (error) {
      return await _deliver(
        await command.agendaOpenFailure(failure: error.failure),
      );
    } on Object {
      return await _deliver(await command.fail(authentication: false));
    } finally {
      _closed = true;
      timer.cancel();
      await _finish(backend, appServiceDirectory, remaining);
    }
  }

  Future<int> _initializationFailed(BridgeCommand command) async {
    try {
      await _wait(
        io.writeStderr(utf8.encode('命令宿主与原生 Bridge 的合同版本不一致，请使用同一命令包中的原生库。\n')),
      );
    } on Object {
      cancel();
      return stoppedExitCode;
    }
    return await _deliver(await command.fail(authentication: false));
  }

  Future<void> _finish(
    _CommandBackend? backend,
    String? appServiceDirectory,
    Duration Function() remaining,
  ) async {
    final appServiceAccount = backend?.appServiceAccount;
    if (backend != null) {
      await backend.dispose().timeout(
        const Duration(seconds: 1),
        onTimeout: () {},
      );
    }
    _command = null;
    final upload = uploadAppService;
    final sinceOutput = _sinceOutput;
    if (upload != null && sinceOutput != null && !_stopped.isCompleted) {
      await _uploadAfterOutput(
        upload,
        appServiceDirectory,
        remaining(),
        _appServiceBudget - sinceOutput.elapsed,
        appServiceAccount,
      );
    }
  }

  Future<void> _prepareInput(BridgeCommand command) async {
    var input = <int>[];
    var eof = false;
    while (true) {
      final request = await _wait(command.inputRequest(input: input, eof: eof));
      if (request.kind == BridgeCommandInputKind.ready) break;
      if (request.prompt.isNotEmpty) {
        await _wait(io.writeStderr(utf8.encode(request.prompt)));
      }
      if (request.kind == BridgeCommandInputKind.body) {
        input = List<int>.of(await _wait(io.readBody()));
        eof = true;
      } else {
        final line = await _wait(
          io.readLine(secret: request.kind == BridgeCommandInputKind.secret),
        );
        if (line == null) {
          eof = true;
        } else {
          input.addAll(line);
        }
      }
    }
    await _wait(command.prepare(input: input));
    input.fillRange(0, input.length, 0);
  }

  Future<int> _executeWithAccount(
    BridgeCommand command,
    BridgeCommandRequirements requirements,
    _CommandBackend backend,
    SecureLocalAccountStore accounts,
    CommandMaterials environment,
    LocalAccountSnapshot? snapshot,
  ) async {
    if (requirements.auth == BridgeCommandAuth.login) {
      return await _login(command, backend, accounts, snapshot);
    }
    if (requirements.auth == BridgeCommandAuth.status &&
        snapshot?.state.account == null) {
      final attempt = await _wait(
        (await backend.ensureClient()).executeCommand(command: command),
      );
      return await _deliver(attempt.result);
    }
    if (requirements.auth == BridgeCommandAuth.logout) {
      return await _logout(command, backend, accounts, snapshot);
    }
    if (snapshot == null || snapshot.state.account == null) {
      return await _deliver(await command.fail(authentication: true));
    }
    if (!snapshot.state.canRestore &&
        requirements.class_ != BridgeCommandClass.local &&
        requirements.auth != BridgeCommandAuth.status) {
      return await _deliver(await command.fail(authentication: true));
    }
    await _wait(
      backend.bindSnapshot(accounts, snapshot, requireRestore: false),
    );
    if (requirements.class_ == BridgeCommandClass.local) {
      return await _executeLocalAgenda(
        command,
        requirements,
        backend,
        accounts,
      );
    }
    final client = await _wait(backend.ensureClient());

    if (requirements.agendaSync) {
      final agenda = await _wait(backend.openAgenda());
      final result = await _wait(
        command.executeAgendaSync(
          client: client,
          agenda: agenda,
          scope: backend.native!,
          configDir: environment.directory,
        ),
      );
      backend.confirmAppServiceAccount();
      return await _deliver(result);
    }

    return await _executeOnline(
      command,
      requirements,
      backend,
      accounts,
      client,
    );
  }

  Future<int> _executeLocalAgenda(
    BridgeCommand command,
    BridgeCommandRequirements requirements,
    _CommandBackend backend,
    SecureLocalAccountStore accounts,
  ) async {
    final agenda = await _wait(backend.openAgenda());
    if (!requirements.schoolCache) {
      final result = await _wait(
        command.executeAgenda(agenda: agenda, scope: backend.native!),
      );
      return await _deliver(result);
    }
    final account = backend.binding!.account;
    final key = await _wait(
      _readCacheKey(
        backend.directory,
        accounts,
        account,
        requireExisting: true,
      ),
    );
    BridgeClient? client;
    try {
      final opened = BridgeClient.openAccount(
        configDir: backend.directory,
        accountId: account.id,
        expectedIdentity: account.username,
        cacheKey: key!,
      );
      client = opened.client;
      final result = await _wait(
        command.executeAgenda(
          agenda: agenda,
          scope: backend.native!,
          client: client,
        ),
      );
      return await _deliver(result);
    } on BridgeInitializationError catch (error) {
      throw _LocalFailure(_mapInitFailure(error));
    } on BridgeError catch (error) {
      throw _LocalFailure(
        error.code == BridgeErrorCode.cacheIdentityMismatch
            ? BridgeCommandFailure.authentication
            : _mapCacheFailure(error.cacheFailure),
      );
    } finally {
      key?.fillRange(0, key.length, 0);
      await client?.dispose();
    }
  }

  AccountLifecycle _lifecycle(
    _CommandBackend backend,
    SecureLocalAccountStore accounts,
  ) => AccountLifecycle(
    directory: backend.directory,
    store: accounts,
    vault: PlatformCredentialVault(
      store: MaterialCredentialStore(accounts.materials),
    ),
    useNativeAgenda: true,
  );

  Future<int> _login(
    BridgeCommand command,
    _CommandBackend backend,
    SecureLocalAccountStore accounts,
    LocalAccountSnapshot? snapshot,
  ) async {
    final client = await _wait(backend.ensureClient());
    await _wait(client.releaseSharedAccountForLogin());
    final attempt = await _wait(client.executeCommand(command: command));
    try {
      final identity = await _wait(client.takeCommandLoginIdentity());
      try {
        final username = await _wait(
          client.commandLoginUsername(identity: identity),
        );
        await _wait(
          _lifecycle(backend, accounts).completeLoginAndActivate(
            LoginInput(
              username: username,
              password: '',
              rememberPassword: true,
            ),
            UserSummary(username: username),
            (activation) async {
              final (:account, :key, :binding) = activation;
              final native = await captureNativeAccount(binding!);
              try {
                await client.activateAccountShared(
                  accountId: account.id,
                  expectedIdentity: account.username,
                  cacheKey: key,
                  scope: native,
                );
              } finally {
                native.dispose();
              }
              await backend.bindSnapshot(accounts, binding.snapshot);
              backend.confirmAppServiceAccount();
            },
            previous: snapshot,
            confirmIdentity: () =>
                client.consumeCommandLoginIdentity(identity: identity),
          ),
        );
      } finally {
        identity.dispose();
      }
    } on BridgeError {
      final succeeded = await attempt.result.authenticationSucceeded();
      return await _deliver(
        succeeded ? await attempt.result.registrationFailed() : attempt.result,
      );
    }
    return await _deliver(await attempt.result.registrationSucceeded());
  }

  Future<int> _logout(
    BridgeCommand command,
    _CommandBackend backend,
    SecureLocalAccountStore accounts,
    LocalAccountSnapshot? snapshot,
  ) async {
    BridgeCommandAttempt? attempt;
    await _wait(
      _lifecycle(backend, accounts).logoutAccount(
        account: snapshot?.state.account,
        snapshot: snapshot,
        clearAccount: false,
        logout: (revoked) async {
          final client = await backend.ensureClient();
          final ticket = await captureNativeAccount(revoked!);
          try {
            if (revoked.snapshot.state.account != null) {
              await _attachCacheForLogout(client, backend, revoked, ticket);
            }
            attempt = await client.executeCommandLogout(
              command: command,
              scope: ticket,
            );
          } finally {
            ticket.dispose();
          }
        },
      ),
    );
    if (attempt case final result?) return _deliver(result.result);
    throw const LocalAccountConflict();
  }

  Future<void> _attachCacheForLogout(
    BridgeClient client,
    _CommandBackend backend,
    SharedAccountBinding revoked,
    BridgeSharedAccount ticket,
  ) async {
    final account = revoked.account;
    if (!await File(
      '${backend.directory}/business-cache/${account.id}.sqlite',
    ).exists())
      return;
    final key = await revoked.accounts.cacheKey(account);
    try {
      await client.bindSharedAccount(
        scope: ticket,
        expectedDiagnosticsUsername: account.username,
      );
      await client.attachAccountCache(
        accountId: account.id,
        expectedIdentity: account.username,
        cacheKey: key,
      );
    } on BridgeError catch (error) {
      if (error.cacheFailure != BridgeCacheFailure.inactive) rethrow;
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  Future<int> _executeOnline(
    BridgeCommand command,
    BridgeCommandRequirements requirements,
    _CommandBackend backend,
    SecureLocalAccountStore accounts,
    BridgeClient client,
  ) async {
    final binding = backend.binding!;
    final isWrite = requirements.class_ == BridgeCommandClass.schoolWrite;
    if (isWrite) {
      await _wait(binding.validate());
    }
    final account = binding.account;
    final key = await _wait(
      _readCacheKey(
        backend.directory,
        accounts,
        account,
        requireExisting: false,
        required: isWrite,
      ),
    );
    Future<BridgeCommandAttempt> runCommand() {
      final work = client.executeCommand(
        command: command,
        expectedIdentity: account.username,
      );
      return requirements.hasTransfer
          ? _withTransferProgress(command, work)
          : work;
    }

    try {
      if (key != null) {
        try {
          await _wait(
            client.attachAccountCache(
              accountId: account.id,
              expectedIdentity: account.username,
              cacheKey: key,
            ),
          );
        } on BridgeError catch (error) {
          if (isWrite ||
              error.code == BridgeErrorCode.cacheIdentityMismatch ||
              error.cacheFailure == BridgeCacheFailure.inactive ||
              error.cacheFailure == BridgeCacheFailure.superseded) {
            rethrow;
          }
        }
      }
      final attempt = await _wait(runCommand());
      if (isWrite) {
        backend.confirmAppServiceAccount();
      }
      await _wait(binding.validate());
      return await _deliver(attempt.result);
    } on BridgeError catch (error) {
      if (error.code == BridgeErrorCode.cacheIdentityMismatch) {
        throw const _LocalFailure(BridgeCommandFailure.authentication);
      }
      if (error.cacheFailure != null) {
        throw _LocalFailure(_mapCacheFailure(error.cacheFailure));
      }
      rethrow;
    } finally {
      key?.fillRange(0, key.length, 0);
    }
  }

  Future<Uint8List?> _readCacheKey(
    String directory,
    SecureLocalAccountStore accounts,
    LocalAccount account, {
    required bool requireExisting,
    bool required = true,
  }) async {
    if (requireExisting &&
        !await File(
          '$directory/business-cache/${account.id}.sqlite',
        ).exists()) {
      throw const _LocalFailure(BridgeCommandFailure.cacheMissing);
    }
    try {
      return await accounts.cacheKey(account);
    } on SecureMaterialException {
      if (required) {
        throw const _LocalFailure(BridgeCommandFailure.cacheKeyMissing);
      }
      return null;
    }
  }

  BridgeCommandFailure _mapInitFailure(BridgeInitializationError error) {
    if (error.code == BridgeErrorCode.cacheIdentityMismatch ||
        error.failure == BridgeInitializationFailure.session) {
      return BridgeCommandFailure.authentication;
    }
    return BridgeCommandFailure.cacheCorrupt;
  }

  BridgeCommandFailure _mapCacheFailure(BridgeCacheFailure? failure) {
    if (failure == null) return BridgeCommandFailure.storage;
    return switch (failure) {
      BridgeCacheFailure.corrupt || BridgeCacheFailure.unsupportedVersion =>
        BridgeCommandFailure.cacheCorrupt,
      BridgeCacheFailure.inactive ||
      BridgeCacheFailure.superseded => BridgeCommandFailure.authentication,
      BridgeCacheFailure.unavailable ||
      BridgeCacheFailure.invalidInput ||
      BridgeCacheFailure.capacity ||
      BridgeCacheFailure.busy => BridgeCommandFailure.storage,
    };
  }

  Future<void> _uploadAfterOutput(
    Future<void> Function(CommandAppServiceContext) upload,
    String? directory,
    Duration remaining,
    Duration remainingAfterOutput,
    ({BridgeSharedAccount scope, String expectedUsername})? account,
  ) async {
    final budget = remaining < remainingAfterOutput
        ? remaining
        : remainingAfterOutput;
    if (budget <= Duration.zero) return;
    try {
      await Future<void>.sync(
        () => upload((directory: directory, budget: budget, account: account)),
      ).timeout(budget);
    } on Object {
      // 应用服务不能改变已经交付的输出、退出码或取消语义。
    }
  }

  Future<T> _withTransferProgress<T>(
    BridgeCommand command,
    Future<T> work,
  ) async {
    final finished = Completer<void>();
    Future<void> report() async {
      String? previous;
      try {
        while (!finished.isCompleted && !_stopped.isCompleted) {
          await Future.any([
            Future<void>.delayed(const Duration(milliseconds: 500)),
            finished.future,
          ]);
          if (finished.isCompleted || _stopped.isCompleted) return;
          final line = command.transferProgressLine();
          if (line != null && line != previous) {
            previous = line;
            await _wait(io.writeStderr(utf8.encode(line)));
          }
        }
      } on _CommandInterrupted {
        // 原命令保留首次取消或期限原因。
      } on Object {
        _progressOutputFailed = true;
        cancel();
      }
    }

    final reporting = report();
    try {
      return await work;
    } finally {
      finished.complete();
      await reporting;
    }
  }

  Future<int> _deliver(BridgeCommandResult result) async {
    final delivery = await result.deliver();
    Future<void> copy(bool output) async {
      try {
        while (true) {
          final bytes = await (output
              ? delivery.nextStdout()
              : delivery.nextStderr());
          if (bytes == null) break;
          await (output ? io.writeStdout(bytes) : io.writeStderr(bytes));
          await (output
              ? delivery.acknowledgeStdout()
              : delivery.acknowledgeStderr());
        }
      } on Object {
        cancel();
        await delivery.fail();
        rethrow;
      }
    }

    try {
      await Future.wait([copy(true), copy(false)]);
      final code = await delivery.finish();
      if (!_progressOutputFailed) _sinceOutput = Stopwatch()..start();
      return _progressOutputFailed ? 7 : code;
    } on Object {
      return stoppedExitCode;
    }
  }
}

final class _CommandBackend {
  _CommandBackend(
    this.directory,
    this.materials,
    this.open, {
    required this.isStopped,
  });

  final String directory;
  final SecureMaterialStore materials;
  final Future<BridgeClient> Function({required String configDir}) open;
  final bool Function() isStopped;

  BridgeClient? _client;
  StreamSubscription<BridgeEvent>? _events;
  BridgeSharedAccount? native;
  SharedAccountBinding? binding;
  ({BridgeSharedAccount scope, String expectedUsername})? appServiceAccount;
  BridgeAgendaStore? _agenda;
  bool closed = false;

  void confirmAppServiceAccount() {
    if ((native, binding) case (final scope?, final confirmed?)) {
      appServiceAccount = (
        scope: scope,
        expectedUsername: confirmed.account.username,
      );
    }
  }

  Future<BridgeClient> ensureClient() async {
    if (closed) throw const _CommandInterrupted(_StopReason.closed);
    if (_client == null) {
      final client = await open(configDir: directory);
      if (closed) {
        await client.dispose();
        throw const _CommandInterrupted(_StopReason.closed);
      }
      if (!isCurrentBridgeContractVersion(client.contractVersion())) {
        await disposeIncompatibleBridgeClient(client);
        throw const _BridgeIncompatibleException();
      }
      try {
        if ((native, binding) case (final scope?, final account?)) {
          await _bindClient(client, scope, account);
        }
        _checkOpen();
      } on Object {
        await client.dispose();
        rethrow;
      }
      _client = client;
      _events = client.subscribeEvents().listen((event) {
        if (event.kind == BridgeEventKind.requestL0BCredential) {
          final requestId = event.requestId;
          if (requestId != null) {
            unawaited(_handleL0bCredential(client, requestId));
          }
        }
      });
    }
    return _client!;
  }

  Future<void> _handleL0bCredential(
    BridgeClient client,
    String requestId,
  ) async {
    if (closed || isStopped()) return;
    final snapshot = binding?.snapshot;
    if (snapshot == null) {
      try {
        client.declineL0BCredential(requestId: requestId);
      } on Object {}
      return;
    }
    try {
      final credential = await MaterialCredentialStore(
        materials,
      ).readForRestore(snapshot);
      if (closed || isStopped()) return;
      if (credential != null && credential.isUsable) {
        client.supplyL0BCredential(
          requestId: requestId,
          password: credential.password,
        );
      } else {
        client.declineL0BCredential(requestId: requestId);
      }
    } on Object {
      if (!closed && !isStopped()) {
        try {
          client.declineL0BCredential(requestId: requestId);
        } on Object {}
      }
    }
  }

  void _checkOpen() {
    if (closed) throw const _CommandInterrupted(_StopReason.closed);
  }

  Future<void> _bindClient(
    BridgeClient client,
    BridgeSharedAccount scope,
    SharedAccountBinding value,
  ) async {
    await value.validate();
    _checkOpen();
    await client.bindSharedAccount(
      scope: scope,
      expectedDiagnosticsUsername: value.account.username,
    );
    await _bindIbuaaTicketKey(client, value);
  }

  Future<void> _bindIbuaaTicketKey(
    BridgeClient client,
    SharedAccountBinding value,
  ) async {
    await value.validate();
    _checkOpen();
    Uint8List? key;
    try {
      try {
        key = await value.accounts.cacheKey(value.account);
      } on Object {
        key = null;
      }
      await value.validate();
      _checkOpen();
      await client.bindIbuaaTicketKey(
        accountId: key == null ? null : value.account.username,
        key: key,
      );
    } finally {
      key?.fillRange(0, key.length, 0);
    }
  }

  Future<void> bindSnapshot(
    SecureLocalAccountStore store,
    LocalAccountSnapshot snapshot, {
    bool requireRestore = true,
  }) async {
    final value = await store.bindSnapshot(
      snapshot,
      requireRestore: requireRestore,
    );
    await value.validate();
    final captured = await BridgeSharedAccount.capture(
      directory: value.directory,
      generation: BigInt.from(value.generation),
      retainSession: value.snapshot.state.canRestore,
    );
    if (closed) {
      captured.dispose();
      throw const _CommandInterrupted(_StopReason.closed);
    }
    if (_client case final client?) {
      await _bindClient(client, captured, value);
    }
    await value.validate();
    if (binding?.generation != value.generation) appServiceAccount = null;
    native?.dispose();
    native = captured;
    binding = value;
  }

  Future<BridgeAgendaStore> openAgenda() async {
    final account = binding!.account;
    return _agenda ??= await BridgeAgendaStore.openShared(
      configDir: directory,
      accountId: account.id,
      scope: native!,
    );
  }

  Future<void> dispose() async {
    if (closed) return;
    closed = true;
    await _events?.cancel();
    _events = null;
    _agenda?.dispose();
    native?.dispose();
    native = null;
    if (_client != null) await _client!.dispose();
  }
}
