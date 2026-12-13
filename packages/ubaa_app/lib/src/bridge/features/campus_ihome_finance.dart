import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../controller/error_mapper.dart' show UbaaErrorMapper;
import '../bridge_exceptions.dart' show BackendException;
import '../live_bridge_mappers.dart';
import '../support/mapping.dart'
    show bridgeMapError, bridgeToBridgeConnectionMode, bridgeToConnectionMode;

Future<CampusAccountSnapshot> bridgeReadCachedCampusAccount(
  BridgeClient client,
) async {
  Future<BridgeCachedCampusSection?> readSection(
    BridgeCampusCacheQuery q,
  ) async {
    try {
      return await client.readCampusCached(query: q);
    } on BridgeError {
      return null;
    }
  }

  final results = await Future.wait<BridgeCachedCampusSection?>([
    readSection(BridgeCampusCacheQuery.profile),
    readSection(BridgeCampusCacheQuery.metrics),
    readSection(BridgeCampusCacheQuery.networkUsage),
  ]);
  final profile = results[0];
  final metrics = results[1];
  final network = results[2];
  return CampusAccountSnapshot(
    identity: profile?.data.profile == null
        ? null
        : mapBridgePortalIdentity(profile!.data.profile!),
    metrics: metrics?.data.metrics == null
        ? null
        : mapBridgeCampusMetrics(metrics!.data.metrics!),
    network: network?.data.networkUsage == null
        ? null
        : mapBridgeNetworkUsage(network!.data.networkUsage!),
  );
}

PortalIdentity mapBridgePortalIdentity(BridgePortalProfile value) =>
    PortalIdentity(
      identity: value.identity,
      department: value.department,
      fetchedAt: DateTime.fromMillisecondsSinceEpoch(
        value.fetchedAt.toInt() * 1000,
        isUtc: true,
      ),
    );

NetworkUsage mapBridgeNetworkUsage(BridgeNetworkUsage data) => NetworkUsage(
  products: [
    for (final p in data.products)
      NetworkProductUsage(
        productName: p.productName,
        used: CampusAmount(value: p.used.value, unit: p.used.unit),
        freeRemaining: switch (p.freeRemaining) {
          final a? => CampusAmount(value: a.value, unit: a.unit),
          null => null,
        },
        billableRemaining: switch (p.billableRemaining) {
          final a? => CampusAmount(value: a.value, unit: a.unit),
          null => null,
        },
      ),
  ],
  remainingExcludesPackages: data.remainingExcludesPackages,
  fetchedAt: DateTime.fromMillisecondsSinceEpoch(
    data.fetchedAt.toInt() * 1000,
    isUtc: true,
  ),
);

Future<FinanceSnapshot?> bridgeReadCachedFinance(BridgeClient client) async {
  try {
    final cached = await client.readFinanceCached();
    if (cached == null) return null;
    return _mapFinance(
      cached.data,
      cached.sourceRoute,
      cached.fetchedAt.toInt(),
      fromCache: true,
      savedForOffline: true,
    );
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

Future<FinanceSnapshot> bridgeFetchFinanceIncomes(BridgeClient client) async {
  try {
    final res = await client.financeIncomes();
    return _mapFinance(
      res.data,
      res.route.resolvedRoute,
      DateTime.now().millisecondsSinceEpoch ~/ 1000,
      fromCache: false,
      savedForOffline: res.savedForOffline,
      saveError: res.saveError?.name,
    );
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

FinanceSnapshot _mapFinance(
  BridgeFinanceIncomes v,
  BridgeConnectionMode route,
  int fetchedAtSeconds, {
  required bool fromCache,
  required bool savedForOffline,
  String? saveError,
}) => FinanceSnapshot(
  entries: [
    for (final e in v.entries)
      FinanceIncome(
        id: e.id,
        project: e.project,
        description: e.description,
        department: e.department,
        projectCode: e.projectCode,
        projectName: e.projectName,
        amountCents: e.amountCents?.toInt(),
        taxCents: e.taxCents?.toInt(),
        paidCents: e.paidCents?.toInt(),
        taxRate: e.taxRate,
        recordedDate: e.recordedDate,
        year: e.year,
        month: e.month,
      ),
  ],
  total: v.total,
  route: bridgeToConnectionMode(route),
  fetchedAt: DateTime.fromMillisecondsSinceEpoch(
    fetchedAtSeconds * 1000,
    isUtc: true,
  ),
  fromCache: fromCache,
  savedForOffline: savedForOffline,
  saveError: saveError,
);

Future<HealthCloudPage> bridgeFetchHealthCloudPage(
  BridgeClient client, {
  String? year,
}) async {
  try {
    final page = await client.healthCloudPage(year: year);
    final report = page.report;
    return HealthCloudPage(
      years: [for (final y in page.years) HealthCloudYear(y.year, y.key)],
      selectedYear: page.selectedYear,
      route: bridgeToConnectionMode(page.route.resolvedRoute),
      report: report == null
          ? null
          : HealthCloudReport(
              weightKg: report.weightKg,
              heightCm: report.heightCm,
              lungMl: report.lungMl,
              reachCm: report.reachCm,
              events: [
                for (final e in report.events)
                  HealthCloudEvent(
                    e.name,
                    result: e.result,
                    score: e.score,
                    grade: e.grade,
                  ),
              ],
            ),
    );
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

/// 普通页面和助手都使用目标读取时的路线。写后回执冲突只能只读核对。
Future<IhomeResult<IhomeAppeal>> bridgeSetIhomeReaction(
  BridgeClient client,
  int id,
  IhomeReaction reaction,
  bool enabled,
  ConnectionMode expectedRoute,
) async {
  final r = await client.ihomeSetReaction(
    id: id,
    reaction: switch (reaction) {
      IhomeReaction.follow => BridgeIhomeReaction.follow,
      IhomeReaction.support => BridgeIhomeReaction.support,
    },
    enabled: enabled,
    expectedRoute: bridgeToBridgeConnectionMode(expectedRoute),
  );
  final route = bridgeToConnectionMode(r.route.resolvedRoute);
  final state = reaction == IhomeReaction.follow
      ? r.data.isFollowed
      : r.data.isSupported;
  if (route != expectedRoute || r.data.id != id || state != enabled) {
    throw BackendException(
      UbaaErrorCode.outcomeUnknown,
      resolvedRoute: route,
      retryable: false,
    );
  }
  return IhomeResult(_mapIhomeAppeal(r.data), route);
}

final class LiveIhomeService implements IhomeService {
  const LiveIhomeService(this._client);

  final BridgeClient _client;

  Future<T> _call<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on BackendException catch (e, stack) {
      Error.throwWithStackTrace(UbaaErrorMapper.fromException(e), stack);
    } on BridgeError catch (e, stack) {
      Error.throwWithStackTrace(
        UbaaErrorMapper.fromException(bridgeMapError(e)),
        stack,
      );
    }
  }

  @override
  Future<IhomeResult<IhomePage>> page(IhomeQuery q) => _call(() async {
    final r = await _client.ihomePage(
      query: BridgeIhomeQuery(
        scope: switch (q.scope) {
          IhomeScope.public => BridgeIhomeScope.public,
          IhomeScope.mine => BridgeIhomeScope.mine,
          IhomeScope.followed => BridgeIhomeScope.followed,
          IhomeScope.appraised => BridgeIhomeScope.appraised,
        },
        page: q.page,
        limit: q.limit,
        keyword: q.keyword,
        filter: switch (q.filter) {
          IhomeFilter.all => BridgeIhomeFilter.all,
          IhomeFilter.newest => BridgeIhomeFilter.newest,
          IhomeFilter.oldest => BridgeIhomeFilter.oldest,
          IhomeFilter.replied => BridgeIhomeFilter.replied,
          IhomeFilter.unreplied => BridgeIhomeFilter.unreplied,
          IhomeFilter.replyTime => BridgeIhomeFilter.replyTime,
        },
        categoryId: q.categoryId,
      ),
    );
    return IhomeResult(
      _mapIhomePage(r.data),
      bridgeToConnectionMode(r.route.resolvedRoute),
    );
  });

  @override
  Future<IhomeResult<IhomeAppeal>> detail(int id, {bool mine = false}) =>
      _call(() async {
        final r = await _client.ihomeDetail(id: id, mine: mine);
        return IhomeResult(
          _mapIhomeAppeal(r.data),
          bridgeToConnectionMode(r.route.resolvedRoute),
        );
      });

  @override
  Future<IhomeResult<IhomeConfig>> config() => _call(() async {
    final r = await _client.ihomeConfig();
    return IhomeResult(
      IhomeConfig(
        supportEnabled: r.data.supportEnabled,
        supportLabel: r.data.supportLabel,
        categories: [
          for (final c in r.data.categories)
            IhomeCategory(id: c.id.toInt(), name: c.name),
        ],
      ),
      bridgeToConnectionMode(r.route.resolvedRoute),
    );
  });

  @override
  Future<IhomeResult<List<IhomeNotice>>> notices() => _call(() async {
    final r = await _client.ihomeNotices();
    return IhomeResult([
      for (final n in r.data) _mapIhomeNotice(n),
    ], bridgeToConnectionMode(r.route.resolvedRoute));
  });

  @override
  Future<IhomeResult<IhomeNotice>> notice(int id) => _call(() async {
    final r = await _client.ihomeNotice(id: id);
    return IhomeResult(
      _mapIhomeNotice(r.data),
      bridgeToConnectionMode(r.route.resolvedRoute),
    );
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

IhomePage _mapIhomePage(BridgeIhomePage v) => IhomePage(
  entries: [
    for (final e in v.entries)
      IhomeEntry(
        appeal: _mapIhomeAppeal(e.appeal),
        evaluation: e.evaluation == null ? null : _mapEval(e.evaluation!),
      ),
  ],
  page: v.page,
  lastPage: v.lastPage,
  total: v.total,
);

IhomeAppeal _mapIhomeAppeal(BridgeIhomeAppeal v) => IhomeAppeal(
  id: v.id.toInt(),
  content: v.content,
  status: v.status,
  category: v.category,
  publishedAt: v.publishedAt,
  departments: v.departments,
  isMine: v.isMine,
  isFollowed: v.isFollowed,
  isSupported: v.isSupported,
  followCount: v.followCount,
  supportCount: v.supportCount,
  replies: [
    for (final r in v.replies)
      IhomeReply(
        content: r.content,
        department: r.department,
        createdAt: r.createdAt,
      ),
  ],
  evaluations: [for (final e in v.evaluations) _mapEval(e)],
  history: [
    for (final h in v.history)
      IhomeHistory(content: h.content, createdAt: h.createdAt),
  ],
);

IhomeEvaluation _mapEval(BridgeIhomeEvaluation v) => IhomeEvaluation(
  id: v.id.toInt(),
  department: v.department,
  speed: v.speed,
  satisfaction: v.satisfaction,
  degree: v.degree,
  content: v.content,
  createdAt: v.createdAt,
);

IhomeNotice _mapIhomeNotice(BridgeIhomeNotice v) => IhomeNotice(
  id: v.id.toInt(),
  title: v.title,
  content: v.content,
  date: v.date,
);
