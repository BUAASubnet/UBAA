import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show
        BridgeClient,
        BridgeError,
        BridgeFinanceMeta,
        BridgeReadMeta,
        BridgeReadOrigin,
        BridgeReadMode;
import 'package:ubaa_app/domain.dart';

import '../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../bridge_exceptions.dart' show BackendException;
import '../live_bridge_mappers.dart';
import '../support/mapping.dart'
    show
        bridgeCacheTime,
        bridgeMapError,
        bridgeReadResult,
        bridgeRequireOnlineRead;

Future<CampusAccountSnapshot> bridgeReadCachedCampusAccount(
  rust.BridgeClient client,
) async {
  Future<(T, rust.BridgeReadMeta)?> safeRead<T>(
    Future<(T, rust.BridgeReadMeta)?> Function() call,
  ) async {
    try {
      return await call();
    } on rust.BridgeError {
      return null;
    } on PanicException {
      return null;
    }
  }

  final profile = await safeRead(
    () => client.portalProfile(mode: rust.BridgeReadMode.cached),
  );
  final metrics = await safeRead(
    () => client.campusMetrics(mode: rust.BridgeReadMode.cached),
  );
  final network = await safeRead(
    () => client.networkUsage(mode: rust.BridgeReadMode.cached),
  );
  return CampusAccountSnapshot(
    identity: profile?.$1,
    metrics: metrics == null ? null : mapBridgeCampusMetrics(metrics.$1),
    network: network?.$1,
  );
}

ReadResult<T> _financeResult<T>(
  T data,
  rust.BridgeFinanceMeta meta,
  String accountId,
) {
  final read = meta.read;
  final cached = read.origin == rust.BridgeReadOrigin.cached;
  return bridgeReadResult(
    data,
    read,
    evidence: DataEvidence(
      accountId: accountId,
      origin: cached ? DataOrigin.persisted : DataOrigin.online,
      complete: read.complete,
      fetchedAt: bridgeCacheTime(
        read.fetchedAt ??
            (cached ? 0 : DateTime.now().millisecondsSinceEpoch ~/ 1000),
      ),
      savedForOffline: meta.savedForOffline,
      cacheFailure: meta.saveError,
    ),
  );
}

Future<ReadResult<FinanceIncomes>?> bridgeReadCachedFinance(
  rust.BridgeClient client,
  String accountId,
) async {
  try {
    final cached = await client.financeIncomes(
      mode: rust.BridgeReadMode.cached,
    );
    if (cached == null) return null;
    final (data, meta) = cached;
    return _financeResult(data, meta, accountId);
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

Future<ReadResult<FinanceIncomes>> bridgeFetchFinanceIncomes(
  rust.BridgeClient client,
  String accountId,
) async {
  try {
    final (data, meta) = bridgeRequireOnlineRead(
      await client.financeIncomes(mode: rust.BridgeReadMode.auto),
    );
    return _financeResult(data, meta, accountId);
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

Future<ReadResult<FinancePrivateReimbursements>?>
bridgeReadCachedFinancePrivateReimbursements(
  rust.BridgeClient client,
  String accountId,
) async {
  try {
    final cached = await client.financePrivateReimbursements(
      mode: rust.BridgeReadMode.cached,
    );
    if (cached == null) return null;
    final (data, meta) = cached;
    return _financeResult(data, meta, accountId);
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

Future<ReadResult<FinancePrivateReimbursements>>
bridgeFetchFinancePrivateReimbursements(
  rust.BridgeClient client,
  String accountId,
) async {
  try {
    final (data, meta) = bridgeRequireOnlineRead(
      await client.financePrivateReimbursements(mode: rust.BridgeReadMode.auto),
    );
    return _financeResult(data, meta, accountId);
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

Future<ReadResult<HealthCloudPage>> bridgeFetchHealthCloudPage(
  rust.BridgeClient client, {
  String? year,
}) async {
  try {
    final (page, meta) = await client.healthCloudPage(year: year);
    return bridgeReadResult(page, meta);
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

Future<ReadResult<DormitorySnapshot>> bridgeFetchDormitorySnapshot(
  rust.BridgeClient client,
) async {
  try {
    final (snapshot, meta) = await client.dormitorySnapshot();
    final meterError = meta.meterError == null
        ? null
        : UbaaErrorMapper.fromException(bridgeMapError(meta.meterError!));
    return bridgeReadResult(snapshot, meta.read, partialError: meterError);
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

/// 普通页面和助手都使用目标读取时的路线。写后回执冲突只能只读核对。
Future<ReadResult<IhomeAppeal>> bridgeSetIhomeReaction(
  rust.BridgeClient client,
  int id,
  IhomeReaction reaction,
  bool enabled,
  ConnectionMode expectedRoute,
) async {
  final (data, meta) = await client.ihomeSetReaction(
    id: id,
    reaction: reaction,
    enabled: enabled,
    expectedRoute: expectedRoute,
  );
  final route = meta.route;
  final state = reaction == IhomeReaction.follow
      ? data.isFollowed
      : data.isSupported;
  if (route != expectedRoute || data.id != id || state != enabled) {
    throw BackendException(
      UbaaErrorCode.outcomeUnknown,
      resolvedRoute: route,
      retryable: false,
    );
  }
  return bridgeReadResult(data, meta);
}

/// 发起诉求携带读取配置时的路线；回执路线不一致时视为结果未知且不重发。
Future<ReadResult<void>> bridgeCreateIhomeAppeal(
  rust.BridgeClient client,
  IhomeCreateAppealRequest request,
  ConnectionMode expectedRoute,
) async {
  final meta = await client.ihomeCreateAppeal(
    request: request,
    expectedRoute: expectedRoute,
  );
  final route = meta.route;
  if (route != expectedRoute) {
    throw BackendException(
      UbaaErrorCode.outcomeUnknown,
      resolvedRoute: route,
      retryable: false,
    );
  }
  return bridgeReadResult<void>(null, meta);
}

/// 提交评价携带读取待评价部门时的路线；回执路线不一致时视为结果未知且不重发。
Future<ReadResult<IhomePendingEvaluationDepartment?>>
bridgeSubmitIhomeEvaluation(
  rust.BridgeClient client,
  IhomeSubmitEvaluationRequest request,
  ConnectionMode expectedRoute,
) async {
  final (data, meta) = await client.ihomeSubmitEvaluation(
    request: request,
    expectedRoute: expectedRoute,
  );
  final route = meta.route;
  if (route != expectedRoute) {
    throw BackendException(
      UbaaErrorCode.outcomeUnknown,
      resolvedRoute: route,
      retryable: false,
    );
  }
  return bridgeReadResult(data, meta);
}

final class LiveIhomeService implements IhomeService {
  const LiveIhomeService(this._client);

  final rust.BridgeClient _client;

  Future<T> _call<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on BackendException catch (e, stack) {
      Error.throwWithStackTrace(UbaaErrorMapper.fromException(e), stack);
    } on rust.BridgeError catch (e, stack) {
      Error.throwWithStackTrace(
        UbaaErrorMapper.fromException(bridgeMapError(e)),
        stack,
      );
    } on PanicException catch (_, stack) {
      Error.throwWithStackTrace(
        UbaaErrorMapper.fromCode(UbaaErrorCode.internalError),
        stack,
      );
    }
  }

  Future<ReadResult<T>> _read<T>(
    Future<(T, rust.BridgeReadMeta)> Function() call,
  ) => _call(() async {
    final (data, meta) = await call();
    return bridgeReadResult(data, meta);
  });

  @override
  Future<ReadResult<IhomePage>> page(IhomeQuery q) =>
      _read(() => _client.ihomePage(query: q));

  @override
  Future<ReadResult<IhomeAppeal>> detail(int id, {bool mine = false}) =>
      _read(() => _client.ihomeDetail(id: id, mine: mine));

  @override
  Future<ReadResult<IhomeConfig>> config() => _read(_client.ihomeConfig);

  @override
  Future<ReadResult<List<IhomeNotice>>> notices() =>
      _read(_client.ihomeNotices);

  @override
  Future<ReadResult<IhomeNotice>> notice(int id) =>
      _read(() => _client.ihomeNotice(id: id));

  @override
  Future<ReadResult<void>> acceptAgreement() => _call(() async {
    final meta = await _client.ihomeAcceptAgreement();
    return bridgeReadResult<void>(null, meta);
  });

  @override
  Future<ReadResult<IhomeAppeal>> setReaction(
    int id,
    IhomeReaction reaction,
    bool enabled,
    ConnectionMode expectedRoute,
  ) => _call(
    () => bridgeSetIhomeReaction(_client, id, reaction, enabled, expectedRoute),
  );

  @override
  Future<ReadResult<void>> createAppeal(
    IhomeCreateAppealRequest request,
    ConnectionMode expectedRoute,
  ) => _call(() => bridgeCreateIhomeAppeal(_client, request, expectedRoute));

  @override
  Future<ReadResult<IhomePendingEvaluationDepartment?>>
  waitEvaluationDepartment(int appealId) =>
      _read(() => _client.ihomeWaitEvaluationDepartment(appealId: appealId));

  @override
  Future<ReadResult<IhomePendingEvaluationDepartment?>> submitEvaluation(
    IhomeSubmitEvaluationRequest request,
    ConnectionMode expectedRoute,
  ) =>
      _call(() => bridgeSubmitIhomeEvaluation(_client, request, expectedRoute));
}
