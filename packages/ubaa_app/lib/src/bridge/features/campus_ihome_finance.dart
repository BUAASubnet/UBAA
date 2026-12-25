import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart'
    as rust
    show
        BridgeClient,
        BridgeError,
        BridgeReadMeta,
        BridgeReadMode,
        NetworkUsage,
        PortalProfile;
import 'package:ubaa_app/domain.dart';

import '../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../bridge_exceptions.dart' show BackendException;
import '../live_bridge_mappers.dart';
import '../support/mapping.dart' show bridgeMapError, bridgeRequireOnlineRead;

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

Future<FinanceSnapshot?> bridgeReadCachedFinance(
  rust.BridgeClient client,
) async {
  try {
    final cached = await client.financeIncomes(
      mode: rust.BridgeReadMode.cached,
    );
    if (cached == null) return null;
    final (data, meta) = cached;
    return FinanceSnapshot(
      entries: data.entries,
      total: data.total,
      route: meta.route,
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(
        (meta.fetchedAt ?? 0) * 1000,
        isUtc: true,
      ),
      fromCache: true,
      savedForOffline: true,
    );
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

Future<FinanceSnapshot> bridgeFetchFinanceIncomes(
  rust.BridgeClient client,
) async {
  try {
    final (data, meta) = bridgeRequireOnlineRead(
      await client.financeIncomes(mode: rust.BridgeReadMode.auto),
    );
    return FinanceSnapshot(
      entries: data.entries,
      total: data.total,
      route: meta.route,
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(
        (meta.fetchedAt ?? DateTime.now().millisecondsSinceEpoch ~/ 1000) *
            1000,
        isUtc: true,
      ),
      fromCache: false,
      savedForOffline: meta.complete,
    );
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

Future<FinancePrivateReimbursementSnapshot?>
bridgeReadCachedFinancePrivateReimbursements(rust.BridgeClient client) async {
  try {
    final cached = await client.financePrivateReimbursements(
      mode: rust.BridgeReadMode.cached,
    );
    if (cached == null) return null;
    final (data, meta) = cached;
    return FinancePrivateReimbursementSnapshot(
      entries: data.entries,
      total: data.total,
      route: meta.route,
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(
        (meta.fetchedAt ?? 0) * 1000,
        isUtc: true,
      ),
      fromCache: true,
      savedForOffline: true,
    );
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

Future<FinancePrivateReimbursementSnapshot>
bridgeFetchFinancePrivateReimbursements(rust.BridgeClient client) async {
  try {
    final (data, meta) = bridgeRequireOnlineRead(
      await client.financePrivateReimbursements(mode: rust.BridgeReadMode.auto),
    );
    return FinancePrivateReimbursementSnapshot(
      entries: data.entries,
      total: data.total,
      route: meta.route,
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(
        (meta.fetchedAt ?? DateTime.now().millisecondsSinceEpoch ~/ 1000) *
            1000,
        isUtc: true,
      ),
      fromCache: false,
      savedForOffline: meta.complete,
    );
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
Future<IhomeResult<IhomeAppeal>> bridgeSetIhomeReaction(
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
  return IhomeResult(data, route);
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

  @override
  Future<IhomeResult<IhomePage>> page(IhomeQuery q) => _call(() async {
    final (data, meta) = await _client.ihomePage(query: q);
    return IhomeResult(data, meta.route);
  });

  @override
  Future<IhomeResult<IhomeAppeal>> detail(int id, {bool mine = false}) =>
      _call(() async {
        final (data, meta) = await _client.ihomeDetail(id: id, mine: mine);
        return IhomeResult(data, meta.route);
      });

  @override
  Future<IhomeResult<IhomeConfig>> config() => _call(() async {
    final (data, meta) = await _client.ihomeConfig();
    return IhomeResult(data, meta.route);
  });

  @override
  Future<IhomeResult<List<IhomeNotice>>> notices() => _call(() async {
    final (data, meta) = await _client.ihomeNotices();
    return IhomeResult(data, meta.route);
  });

  @override
  Future<IhomeResult<IhomeNotice>> notice(int id) => _call(() async {
    final (data, meta) = await _client.ihomeNotice(id: id);
    return IhomeResult(data, meta.route);
  });

  @override
  Future<IhomeResult<IhomeAppeal>> setReaction(
    int id,
    IhomeReaction reaction,
    bool enabled,
    ConnectionMode expectedRoute,
  ) => _call(
    () => bridgeSetIhomeReaction(_client, id, reaction, enabled, expectedRoute),
  );
}
