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
        BridgeReadMode,
        NetworkUsage,
        PortalProfile;
import 'package:ubaa_app/domain.dart';

import '../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../bridge_exceptions.dart' show BackendException;
import '../live_bridge_mappers.dart';
import '../support/mapping.dart'
    show
        bridgeCacheMaintenanceFailure,
        bridgeCacheTime,
        bridgeMapError,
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
    identity: profile == null ? null : mapBridgePortalIdentity(profile.$1),
    metrics: metrics == null ? null : mapBridgeCampusMetrics(metrics.$1),
    network: network == null ? null : mapBridgeNetworkUsage(network.$1),
  );
}

PortalIdentity mapBridgePortalIdentity(rust.PortalProfile value) =>
    PortalIdentity(
      identity: value.identity,
      department: value.department,
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(
        value.fetchedAt * 1000,
        isUtc: true,
      ),
    );

NetworkUsage mapBridgeNetworkUsage(rust.NetworkUsage data) => NetworkUsage(
  products: data.products,
  remainingExcludesPackages: data.remainingExcludesPackages,
  fetchedAt: DateTime.fromMillisecondsSinceEpoch(
    data.fetchedAt * 1000,
    isUtc: true,
  ),
);

ReadResult<T> _financeResult<T>(
  T data,
  rust.BridgeFinanceMeta meta,
  String accountId,
) {
  final read = meta.read;
  final cached = read.origin == rust.BridgeReadOrigin.cached;
  return ReadResult(
    data: data,
    resolvedRoute: read.route,
    evidence: DataEvidence(
      accountId: accountId,
      origin: cached ? DataOrigin.persisted : DataOrigin.online,
      complete: read.complete,
      fetchedAt: bridgeCacheTime(
        read.fetchedAt ??
            (cached ? 0 : DateTime.now().millisecondsSinceEpoch ~/ 1000),
      ),
      savedForOffline: meta.savedForOffline,
      cacheFailure: bridgeCacheMaintenanceFailure(meta.saveError),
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

Future<HealthCloudPage> bridgeFetchHealthCloudPage(
  rust.BridgeClient client, {
  String? year,
}) async {
  try {
    final (page, meta) = await client.healthCloudPage(year: year);
    return HealthCloudPage(
      years: page.years,
      selectedYear: page.selectedYear,
      route: meta.route,
      report: page.report,
    );
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

Future<DormitorySnapshot> bridgeFetchDormitorySnapshot(
  rust.BridgeClient client,
) async {
  try {
    final (snapshot, _) = await client.dormitorySnapshot();
    return snapshot;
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
  return ReadResult(data: data, resolvedRoute: route);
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
    return ReadResult(data: data, resolvedRoute: meta.route);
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
  Future<ReadResult<IhomeAppeal>> setReaction(
    int id,
    IhomeReaction reaction,
    bool enabled,
    ConnectionMode expectedRoute,
  ) => _call(
    () => bridgeSetIhomeReaction(_client, id, reaction, enabled, expectedRoute),
  );
}
