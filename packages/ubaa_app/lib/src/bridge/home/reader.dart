import 'dart:async';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_app/src/backend.dart';
import 'package:ubaa_app/src/bridge/context.dart';
import '../assignments/projection.dart' show bridgeJudgeSummaryDetails;
import '../cache/lifecycle.dart' show bridgeAwaitOfflineScope;
import '../features/schedule/projection.dart' show bridgeTodayDetail;
import '../features/signin/projection.dart' show bridgeSigninCacheDate;
import '../features/ygdk/cache.dart' show HomeYgdkRead;
import 'cache.dart' show bridgeCachedHomeProjection;
import '../read/cache_query.dart' show bridgeReadCachedQuery;
import '../support/mapping.dart'
    show
        bridgeCacheMaintenanceFailure,
        bridgeCacheTime,
        bridgeMapError,
        bridgeToBridgeConnectionMode,
        bridgeToConnectionMode;
part 'cache_read.dart';

Future<OfflineHomeRead> bridgeReadCachedHome(
  BridgeContext backend,
  RoutePolicy policy, {
  bool includeToday = true,
}) async {
  await bridgeAwaitOfflineScope(backend);
  final cache = backend.cache.handle;
  final account = backend.cache.account;
  if (cache == null || account == null) return OfflineHomeRead(const []);
  const route = BridgeConnectionMode.direct;
  BackendException? failure;
  Future<(T?, BackendException?)> readPart<T>(
    Future<T?> Function() read,
  ) async {
    try {
      return (await read(), null);
    } on BridgeError catch (error) {
      return (null, bridgeMapError(error));
    }
  }

  final todayFuture = includeToday
      ? readPart(() => cache.readToday(route: route))
      : Future.value((null, null));
  final judgeFuture = readPart(
    () => cache.readJudge(route: route, includeExpired: false),
  );
  const queryFeatures = [
    FeatureId.signin,
    FeatureId.spoc,
    FeatureId.ygdk,
    FeatureId.exam,
  ];
  final featureFutures = [
    for (final feature in queryFeatures)
      bridgeReadCachedQuery(backend, feature, const FeatureQuery(), policy),
  ];
  final bykcFuture = bridgeReadCachedQuery(
    backend,
    FeatureId.bykc,
    const FeatureQuery(view: FeatureQueryView.bykcChosenCourses),
    policy,
  );
  final cgyyFuture = bridgeReadCachedQuery(
    backend,
    FeatureId.cgyy,
    const FeatureQuery(view: FeatureQueryView.cgyyOrders),
    policy,
  );

  await Future.wait<Object?>([
    todayFuture,
    judgeFuture,
    ...featureFutures,
    bykcFuture,
    cgyyFuture,
  ]);

  final (today, todayError) = await todayFuture;
  failure ??= todayError;
  final (judge, judgeError) = await judgeFuture;
  failure ??= judgeError;
  final additional = <CachedFeatureProjection>[];
  for (var i = 0; i < queryFeatures.length; i++) {
    final read = await featureFutures[i];
    failure ??= read.error;
    if (read.projection case final value?) {
      additional.add(_copyCachedHomeFeature(queryFeatures[i], value));
    }
  }
  final bykc = await bykcFuture;
  failure ??= bykc.error;
  final cgyy = await cgyyFuture;
  failure ??= cgyy.error;
  return OfflineHomeRead([
    if (bykc.projection != null) bykc.projection!,
    if (cgyy.projection != null) cgyy.projection!,
    ...additional,
    if (today != null) _cachedTodayProjection(account.id, today),
    if (judge != null) _cachedJudgeProjection(account.id, judge),
  ], error: failure);
}

CachedFeatureProjection _copyCachedHomeFeature(
  FeatureId feature,
  CachedFeatureProjection value,
) => CachedFeatureProjection(
  feature: feature,
  accountId: value.accountId,
  route: value.route,
  fetchedAt: value.fetchedAt,
  complete: value.complete,
  scopeDate: value.scopeDate,
  details: value.details,
  overview: value.overview,
);

CachedFeatureProjection _cachedTodayProjection(
  String accountId,
  BridgeCachedToday today,
) => CachedFeatureProjection(
  feature: FeatureId.schedule,
  accountId: accountId,
  route: bridgeToConnectionMode(today.sourceRoute),
  fetchedAt: bridgeCacheTime(today.fetchedAt.toInt()),
  complete: today.complete,
  scopeDate: today.date,
  details: today.data.map(bridgeTodayDetail),
);

CachedFeatureProjection _cachedJudgeProjection(
  String accountId,
  BridgeCachedJudge judge,
) => CachedFeatureProjection(
  feature: FeatureId.judge,
  accountId: accountId,
  route: bridgeToConnectionMode(judge.sourceRoute),
  fetchedAt: bridgeCacheTime(judge.fetchedAt.toInt()),
  complete: judge.complete,
  details: bridgeJudgeSummaryDetails(judge.data, includeExpired: false),
);
