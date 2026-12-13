part of 'assistant.dart';

final class _AccountSync implements AiSyncService {
  const _AccountSync(this.owner);
  final AccountAssistant owner;
  AiProfileStore get _store => owner._store;

  BridgeClient get _client {
    final client = owner.syncClient;
    if (client == null) throw const AiException('同步需要已登录的直连客户端');
    return client(_store.accountId);
  }

  Future<T> _access<T>(Future<T> Function() action) async {
    final revision = owner._revision;
    try {
      await owner._validateOwner(revision);
      final result = await action();
      await owner._validateOwner(revision);
      return result;
    } on AiException {
      rethrow;
    } on BridgeAiSyncError catch (error) {
      throw _syncFailure(error.failure);
    } on LocalAccountConflict {
      throw const AiException('账号已变更，请重新打开同步设置');
    } on SecureMaterialException {
      throw const AiException('无法安全保存或读取同步密钥，请检查系统安全存储');
    } on Object {
      throw const AiException('无法完成同步操作，请检查本机数据和账号');
    }
  }

  Future<T> _withSync<T>(
    Future<T> Function(BridgeAiSync handle, String? previous) action, {
    bool setup = false,
    String? recoveryCode,
  }) => _access(() async {
    final previous = await _store.syncCode();
    if (!setup && previous == null) {
      throw const AiException('本机缺少密钥，请停用后用恢复码启用');
    }
    final binding = await _store.syncBinding();
    return owner.withMemories(
      (memories) => _access(() async {
        final handle = await owner.openSync(
          memories: memories,
          accountId: _store.accountId,
          owner: binding.account.username,
          code: recoveryCode ?? previous,
        );
        try {
          await _store.validateOwner();
          if (owner._closed) throw const LocalAccountConflict();
          return await action(handle, previous);
        } finally {
          handle.dispose();
        }
      }),
    );
  });

  @override
  Future<AiSyncState> state() => _access(() async {
    final enabled = await (await owner._database()).syncEnabled();
    final hasKey = await _store.syncCode() != null;
    final pendingId = enabled && hasKey
        ? await _withSync((handle, _) => handle.pendingId())
        : null;
    return (enabled: enabled, hasKey: hasKey, pendingId: pendingId);
  });

  @override
  Future<void> enableConfirmed({String? recoveryCode}) => _withSync(
    (handle, previous) async {
      final revision = owner._revision;
      final verified = await handle.verify(
        client: _client,
        recover: recoveryCode != null,
      );
      owner._check(revision);
      await _store.saveVerifiedSyncCode(previous, verified);
      owner._check(revision);
      await handle.enable();
    },
    setup: true,
    recoveryCode: recoveryCode,
  );

  @override
  Future<String> recoveryCode() => _access(() async {
    final code = await _store.syncCode();
    if (code == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(code)) {
      throw const AiException('本机没有可用的恢复码');
    }
    return code;
  });

  @override
  Future<void> disable() => _access(() async {
    final db = await owner._database();
    final scope = await captureNativeAccount(await _store.syncBinding());
    try {
      await db.disableSync(scope: scope);
    } finally {
      scope.dispose();
    }
  });

  @override
  Future<String> checkPending(String id) => _withSync((handle, _) async {
    await handle.checkPending(client: _client, id: id);
    return '已核实上次操作，未发起新写入。请检查是否还有未同步的内容。';
  });

  @override
  Future<void> dismissPending(String id) =>
      _withSync((handle, _) => handle.dismissPending(id: id));

  @override
  Future<String> run({bool clearConfirmed = false}) => _withSync((
    handle,
    _,
  ) async {
    // 本机合并可能已提交，即使后续云盘发布失败也要刷新订阅者。
    final result = await handle
        .run(client: _client, clearConfirmed: clearConfirmed)
        .whenComplete(owner.memories.notifyChanged);
    if (result.reconciled) return '已核实上次操作，本次未执行新的同步或清除。';
    if (clearConfirmed) return '已清除本机对话和记忆，${result.recycled} 份旧快照已移入云盘回收站。';
    final conflict = result.conflicts > 0
        ? '已保留 ${result.conflicts} 份冲突副本。'
        : '';
    return '同步完成，本机更新 ${result.changed} 条。${result.published ? '已上传加密快照。' : ''}$conflict';
  });
}

AiException _syncFailure(BridgeAiSyncFailure failure) =>
    AiException(switch (failure) {
      BridgeAiSyncFailure.busy => '本账号正在同步，请等待当前操作结束',
      BridgeAiSyncFailure.changed =>
        '同步期间数据有变化。若两台设备同时首次同步，请先保留两份恢复码和快照，查看下方冲突指引。',
      BridgeAiSyncFailure.disabled => '同步已停用，请重新打开设置',
      BridgeAiSyncFailure.revoked => '无法核实直连账号或权限已撤销，请重新登录',
      BridgeAiSyncFailure.invalidKey =>
        '密钥不匹配或没有可恢复的快照。请核对账号和恢复码。若两台设备同时首次同步，请保留原件并查看下方冲突指引。',
      BridgeAiSyncFailure.invalidData => '快照内容无法验证，未导入',
      BridgeAiSyncFailure.local => '无法读取或保存本机助手数据',
      BridgeAiSyncFailure.remote => '云盘操作未完成，请检查直连网络、权限和同步目录',
      BridgeAiSyncFailure.outcomeUnknown => '云盘写入结果未知。请核对上次操作，不要重复提交。',
      BridgeAiSyncFailure.capacity => '同步数据超过容量限制，请精简后再同步',
    });
