part of 'reader.dart';

Future<FeatureReadTask?> bridgeBeginEvaluationRead(
  BridgeContext backend,
  FeatureQuery? query, {
  LocalAccount? expectedAccount,
}) async {
  final selected = query ?? const FeatureQuery();
  if (!bridgeIsEvaluationCacheQuery(FeatureId.evaluation, selected))
    return null;
  await bridgeAwaitOfflineScope(backend);
  final generation = backend.cache.generation;
  final account = expectedAccount ?? backend.cache.account;
  final cache = account != null && account.id == backend.cache.account?.id
      ? backend.cache.handle
      : null;
  try {
    final task = cache == null
        ? await backend.client.beginEvaluationOnline(
            expectedIdentity: account?.username,
          )
        : await backend.client.beginEvaluationScan(cache: cache);
    try {
      bridgeCheckOfflineGeneration(backend, generation);
    } catch (_) {
      task.cancel();
      rethrow;
    }
    return _EvaluationFeatureTask(
      backend,
      cache,
      account,
      selected,
      task,
      generation,
    );
  } on BridgeError catch (error, stack) {
    Error.throwWithStackTrace(bridgeMapError(error), stack);
  }
}

final class _EvaluationFeatureTask implements FeatureReadTask {
  _EvaluationFeatureTask(
    this.backend,
    this.cache,
    this.account,
    this.query,
    this.task,
    this.generation,
  );
  final BridgeContext backend;
  final BridgeOfflineCache? cache;
  final LocalAccount? account;
  final FeatureQuery query;
  final BridgeEvaluationScan task;
  final int generation;
  bool _cancelled = false;
  BridgeConnectionMode? _oldProjectionRoute;
  CachedFeatureProjection? _oldProjection;
  bool _oldProjectionLoaded = false;

  Future<CachedFeatureProjection?> _readOldProjection(
    BridgeConnectionMode route,
  ) async {
    if (_oldProjectionLoaded && _oldProjectionRoute == route) {
      return _oldProjection;
    }
    _oldProjectionRoute = route;
    _oldProjectionLoaded = true;
    final c = cache, a = account;
    if (c == null || a == null) return null;
    try {
      return _oldProjection = await bridgeCachedEvaluationProjection(
        c,
        a,
        query,
        route,
      );
    } on BridgeError {
      return _oldProjection = null;
    }
  }

  @override
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    task.cancel();
  }

  void _validate() {
    bridgeCheckOfflineGeneration(backend, generation);
    if (_cancelled)
      throw const BackendException(UbaaErrorCode.operationConflict);
  }

  @override
  Future<FeatureReadBatch> next() async {
    _validate();
    try {
      final batch = await backend.client.nextEvaluationScan(task: task);
      _validate();
      if (!batch.finished && batch.completedCourseLists == 0) {
        return const FeatureReadBatch(
          FeatureResult.success(summary: '正在核实评教任务'),
          finished: false,
          publish: false,
        );
      }
      var result = await _finishEvaluationRefresh(
        backend,
        cache,
        account,
        query,
        batch.refresh,
        readOld: _readOldProjection,
      );
      if (batch.error case final error?) {
        result = FeatureResult.partial(
          error: UbaaErrorMapper.fromObject(bridgeMapError(error)),
          summary: result.summary,
          details: result.details,
          overview: result.overview,
          resolvedRoute: result.resolvedRoute,
          evidence: result.evidence,
        );
      }
      _validate();
      return FeatureReadBatch(result, finished: batch.finished);
    } on BridgeError catch (error, stack) {
      Error.throwWithStackTrace(bridgeMapError(error), stack);
    }
  }
}
