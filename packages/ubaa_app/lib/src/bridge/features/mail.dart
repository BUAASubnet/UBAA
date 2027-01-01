import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show
        BridgeClient,
        BridgeError,
        BridgeReadMeta,
        BridgeReadMode,
        BridgeReadOrigin;

import '../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../bridge_exceptions.dart' show BackendException;
import '../support/mapping.dart'
    show
        bridgeCacheTime,
        bridgeMapError,
        bridgeReadResult,
        bridgeRequireOnlineRead;

/// 生产环境校园邮箱服务：封装全部 `mail*` Bridge 方法并保留离线快照语义。
final class LiveMailService implements MailService {
  const LiveMailService(this._client, {required this.accountId});

  final rust.BridgeClient _client;
  final String Function() accountId;

  Future<T> _call<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on BackendException catch (error, stack) {
      Error.throwWithStackTrace(UbaaErrorMapper.fromException(error), stack);
    } on rust.BridgeError catch (error, stack) {
      Error.throwWithStackTrace(
        UbaaErrorMapper.fromException(bridgeMapError(error)),
        stack,
      );
    } on PanicException catch (_, stack) {
      Error.throwWithStackTrace(
        UbaaErrorMapper.fromCode(UbaaErrorCode.internalError),
        stack,
      );
    }
  }

  ReadResult<T> _wrapRead<T>(T data, rust.BridgeReadMeta meta) {
    final cached = meta.origin == rust.BridgeReadOrigin.cached;
    return bridgeReadResult<T>(
      data,
      meta,
      evidence: DataEvidence(
        accountId: accountId(),
        origin: cached ? DataOrigin.persisted : DataOrigin.online,
        complete: meta.complete,
        fetchedAt: bridgeCacheTime(
          meta.fetchedAt ??
              (cached ? 0 : DateTime.now().millisecondsSinceEpoch ~/ 1000),
        ),
        savedForOffline: cached,
      ),
    );
  }

  @override
  Future<MailBindingStatus> bindingStatus() => _call(_client.mailBindingStatus);

  @override
  Future<MailBindingStatus> setCredential({
    required String email,
    required String password,
    List<String> aliases = const [],
  }) => _call(
    () => _client.mailSetCredential(
      email: email,
      password: password,
      aliases: aliases,
    ),
  );

  @override
  Future<MailBindingStatus> verifyAndBind({
    required String email,
    required String password,
  }) =>
      _call(() => _client.mailVerifyAndBind(email: email, password: password));

  @override
  Future<MailBindingStatus> addAlias({
    required int bindingEpoch,
    required String alias,
  }) => _call(
    () => _client.mailAddAlias(bindingEpoch: bindingEpoch, alias: alias),
  );

  @override
  Future<MailBindingStatus> removeAlias({
    required int bindingEpoch,
    required String alias,
  }) => _call(
    () => _client.mailRemoveAlias(bindingEpoch: bindingEpoch, alias: alias),
  );

  @override
  Future<MailBindingStatus> clearCredential() =>
      _call(_client.mailClearCredential);

  @override
  Future<ReadResult<List<MailFolder>>?> cachedFolders(int bindingEpoch) =>
      _call(() async {
        final result = await _client.mailFolders(
          bindingEpoch: bindingEpoch,
          mode: rust.BridgeReadMode.cached,
        );
        if (result == null) return null;
        final (data, meta) = result;
        return _wrapRead(data, meta);
      });

  @override
  Future<ReadResult<List<MailFolder>>> fetchFolders(int bindingEpoch) =>
      _call(() async {
        final (data, meta) = bridgeRequireOnlineRead(
          await _client.mailFolders(
            bindingEpoch: bindingEpoch,
            mode: rust.BridgeReadMode.direct,
          ),
        );
        return _wrapRead(data, meta);
      });

  @override
  Future<ReadResult<MailInboxSnapshot>?> cachedList(
    int bindingEpoch,
    MailQuery query,
  ) => _call(() async {
    final result = await _client.mailList(
      bindingEpoch: bindingEpoch,
      query: query,
      mode: rust.BridgeReadMode.cached,
    );
    if (result == null) return null;
    final (data, meta) = result;
    return _wrapRead(data, meta);
  });

  @override
  Future<ReadResult<MailInboxSnapshot>> fetchList(
    int bindingEpoch,
    MailQuery query,
  ) => _call(() async {
    final (data, meta) = bridgeRequireOnlineRead(
      await _client.mailList(
        bindingEpoch: bindingEpoch,
        query: query,
        mode: rust.BridgeReadMode.direct,
      ),
    );
    return _wrapRead(data, meta);
  });

  @override
  Future<MailDetail> detail({
    required int bindingEpoch,
    required MailTarget target,
    bool allowLarge = false,
  }) => _call(
    () => _client.mailDetail(
      bindingEpoch: bindingEpoch,
      target: target,
      allowLarge: allowLarge,
    ),
  );

  @override
  Future<MailReplyTemplate> replyTemplate({
    required int bindingEpoch,
    required MailTarget target,
    bool replyAll = false,
  }) => _call(
    () => _client.mailReplyTemplate(
      bindingEpoch: bindingEpoch,
      target: target,
      replyAll: replyAll,
    ),
  );

  @override
  Future<void> downloadAttachment({
    required int bindingEpoch,
    required MailTarget target,
    required int index,
    required String path,
  }) => _call(
    () => _client.mailDownloadAttachment(
      bindingEpoch: bindingEpoch,
      target: target,
      index: index,
      path: path,
    ),
  );

  @override
  Future<void> setSeen({
    required int bindingEpoch,
    required MailTarget target,
    required bool value,
  }) => _call(
    () => _client.mailSetSeen(
      bindingEpoch: bindingEpoch,
      target: target,
      value: value,
    ),
  );

  @override
  Future<void> setFlagged({
    required int bindingEpoch,
    required MailTarget target,
    required bool value,
  }) => _call(
    () => _client.mailSetFlagged(
      bindingEpoch: bindingEpoch,
      target: target,
      value: value,
    ),
  );

  @override
  Future<MailTrashOutcome> moveToTrash({
    required int bindingEpoch,
    required MailTarget target,
  }) => _call(
    () => _client.mailMoveToTrash(bindingEpoch: bindingEpoch, target: target),
  );

  @override
  Future<MailSendOutcome> send({
    required int bindingEpoch,
    required MailComposeRequest request,
  }) => _call(
    () => _client.mailSend(bindingEpoch: bindingEpoch, request: request),
  );

  @override
  Future<MailDraftSaved> saveDraft({
    required int bindingEpoch,
    required MailComposeRequest request,
  }) => _call(
    () => _client.mailSaveDraft(bindingEpoch: bindingEpoch, request: request),
  );
}
