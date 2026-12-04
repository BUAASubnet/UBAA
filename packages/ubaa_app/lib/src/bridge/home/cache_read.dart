part of 'reader.dart';

Future<HomeYgdkRead> bridgeReadYgdkHome(BridgeContext backend) async {
  await bridgeAwaitOfflineScope(backend);
  final cache = backend.cache.handle, account = backend.cache.account;
  if (cache != null && account != null) {
    final value = await backend.client.homeYgdkCached(cache: cache);
    return HomeYgdkRead(
      value.result.data,
      value.result.route.resolvedRoute,
      state: value.state,
      cache: cache,
      account: account,
    );
  }
  final value = await backend.client.ygdkOverview();
  return HomeYgdkRead(value.data, value.route.resolvedRoute);
}

Future<FeatureResult> bridgeFinishHomeRefresh(
  BridgeContext backend,
  BridgeOfflineCache? cache,
  LocalAccount? account,
  FeatureId feature,
  FeatureQuery query,
  FeatureResult online,
  BridgeHomeRefreshState? state,
) => _finishHomeRefresh(
  backend,
  cache,
  account,
  (feature: feature, query: query),
  online,
  state,
  null,
);

Future<FeatureResult> bridgeFinishSpocRefresh(
  BridgeContext backend,
  BridgeOfflineCache? cache,
  LocalAccount? account,
  FeatureQuery query,
  FeatureResult online,
  BridgeHomeRefreshState? state,
  Future<CachedFeatureProjection?> Function(BridgeConnectionMode) readOld,
) => _finishHomeRefresh(
  backend,
  cache,
  account,
  (feature: FeatureId.spoc, query: query),
  online,
  state,
  readOld,
);

Future<FeatureResult> _finishHomeRefresh(
  BridgeContext backend,
  BridgeOfflineCache? cache,
  LocalAccount? account,
  ({FeatureId feature, FeatureQuery query}) target,
  FeatureResult online,
  BridgeHomeRefreshState? state,
  Future<CachedFeatureProjection?> Function(BridgeConnectionMode)? readOld,
) async {
  if (state == null || cache == null || account == null) return online;
  if (backend.cache.account?.id != account.id)
    throw const BackendException(UbaaErrorCode.operationConflict);
  var details = online.details;
  var overview = online.overview;
  final superseded = state.saveError == BridgeCacheFailure.superseded;
  var origin = superseded && state.preservedPrevious
      ? DataOrigin.persisted
      : DataOrigin.online;
  var fetched = bridgeCacheTime(state.fetchedAt.toInt());
  if (!superseded &&
      !state.complete &&
      state.preservedPrevious &&
      online.resolvedRoute != null) {
    final old = await _loadOldHomeProjection(
      cache,
      account,
      target,
      bridgeToBridgeConnectionMode(online.resolvedRoute!),
      readOld,
    );
    if (old != null) {
      final merged = _mergeOldHomeProjection(target, old, online, fetched);
      details = merged.details;
      overview = merged.overview;
      origin = merged.origin;
      fetched = merged.fetched;
    }
  }
  final complete =
      state.complete &&
      !(online.overview is YgdkOverview &&
          (online.overview as YgdkOverview).records?.errorCode != null);
  final evidence = DataEvidence(
    accountId: account.id,
    origin: origin,
    fetchedAt: fetched,
    complete: complete,
    savedForOffline:
        state.savedForOffline || (superseded && state.preservedPrevious),
    cacheFailure: bridgeCacheMaintenanceFailure(state.saveError),
    scopeDate: state.scopeDate == null
        ? null
        : bridgeSigninCacheDate(state.scopeDate!),
  );
  return online.isEmpty && complete
      ? FeatureResult.empty(
          overview: overview,
          resolvedRoute: online.resolvedRoute,
          evidence: evidence,
        )
      : FeatureResult.success(
          summary: complete ? online.summary : '部分内容尚未更新完成',
          details: details,
          overview: overview,
          resolvedRoute: online.resolvedRoute,
          evidence: evidence,
        );
}

Future<CachedFeatureProjection?> _loadOldHomeProjection(
  BridgeOfflineCache cache,
  LocalAccount account,
  ({FeatureId feature, FeatureQuery query}) target,
  BridgeConnectionMode route,
  Future<CachedFeatureProjection?> Function(BridgeConnectionMode)? readOld,
) async {
  try {
    return readOld != null
        ? await readOld(route)
        : await bridgeCachedHomeProjection(
            cache,
            account,
            target.feature,
            target.query,
            route,
          );
  } on BridgeError {
    /* 本地损坏不能抹掉刚取得的合法在线部分。 */
    return null;
  }
}

({
  List<FeatureDetail> details,
  FeatureOverview? overview,
  DataOrigin origin,
  DateTime fetched,
})
_mergeOldHomeProjection(
  ({FeatureId feature, FeatureQuery query}) target,
  CachedFeatureProjection old,
  FeatureResult online,
  DateTime fetched,
) {
  if (target.feature == FeatureId.ygdk &&
      old.complete &&
      old.overview is YgdkOverview &&
      online.overview is YgdkOverview &&
      (old.overview as YgdkOverview).classifyId ==
          (online.overview as YgdkOverview).classifyId &&
      (old.overview as YgdkOverview).termId ==
          (online.overview as YgdkOverview).termId) {
    final saved = old.overview as YgdkOverview;
    return (
      details: online.details,
      overview: YgdkOverview(
        termCount: saved.termCount,
        classifyId: saved.classifyId,
        classifyName: saved.classifyName,
        defaultItemId: saved.defaultItemId,
        defaultItemName: saved.defaultItemName,
        termId: saved.termId,
        termName: saved.termName,
        termTarget: saved.termTarget,
        weekCount: saved.weekCount,
        weekTarget: saved.weekTarget,
        monthCount: saved.monthCount,
        monthTarget: saved.monthTarget,
        dayCount: saved.dayCount,
        goodCount: saved.goodCount,
        records: (online.overview as YgdkOverview).records,
      ),
      origin: DataOrigin.mixed,
      fetched: old.fetchedAt,
    );
  }
  if (target.feature == FeatureId.spoc) {
    var details = old.details;
    var origin = DataOrigin.persisted;
    if (target.query.view == FeatureQueryView.summary &&
        old.overview is SpocTermOverview &&
        online.overview is SpocTermOverview &&
        (old.overview as SpocTermOverview).termCode ==
            (online.overview as SpocTermOverview).termCode) {
      final ids = old.details
          .map(
            (item) =>
                (item.presentation as SpocAssignmentPresentation).assignmentId,
          )
          .toSet();
      final added = online.details
          .where(
            (item) => !ids.contains(
              (item.presentation as SpocAssignmentPresentation).assignmentId,
            ),
          )
          .toList();
      if (added.isNotEmpty) {
        details = [...details, ...added];
        origin = DataOrigin.mixed;
      }
    }
    return (
      details: details,
      overview: old.overview,
      origin: origin,
      fetched: old.fetchedAt,
    );
  }
  return (
    details: online.details,
    overview: online.overview,
    origin: DataOrigin.online,
    fetched: fetched,
  );
}
