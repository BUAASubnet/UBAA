import 'dart:async';
import 'package:meta/meta.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_app/src/contracts/recovery.dart';
import '../../state/models.dart' show controllerHomeDefaultFeatures;
import '../../state/state.dart' show AsyncOperationScope;
import '../../state/types.dart' show AppPhase;
import '../refresh.dart' show ControllerRefresh;

mixin ControllerHomeRefresh on ControllerRefresh {
  Iterable<FeatureId> get _homeRefreshFeatures {
    final features = controllerHomeDefaultFeatures.where(
      (feature) => featureAudience(feature).matches(accountScope),
    );
    if (!internalUsesWeeklyHomeSchedule) return features;
    return features.where((feature) => feature != FeatureId.schedule);
  }

  @override
  @internal
  Future<void> internalRefreshHome({
    Iterable<FeatureId>? only,
    bool writeReadback = false,
    bool firstBatch = false,
    bool judgeFirstBatch = false,
  }) async {
    if (internalDisposed || internalClearingBusinessCache) return;
    final batchScope = AsyncOperationScope.capture(this);
    final returnsEarly = firstBatch || judgeFirstBatch;
    final visible = <Future<void>>[];
    void trackVisible(FeatureId feature, Future<void> complete) {
      final tracked = _visibleHomeFuture(
        feature,
        complete,
        firstBatch: firstBatch,
        judgeFirstBatch: judgeFirstBatch,
        allowExamEarly: only != null || writeReadback,
      );
      if (tracked != null) visible.add(tracked);
    }

    final joining = <Future<void>>[];
    final features = <FeatureId>[];
    for (final feature in (only ?? _homeRefreshFeatures).toSet()) {
      final pending = writeReadback
          ? null
          : internalPendingFeatureRead(feature, null);
      if (pending != null) {
        joining.add(pending);
        trackVisible(feature, pending);
      } else {
        features.add(feature);
      }
    }
    if (features.isEmpty) {
      await Future.wait(returnsEarly ? visible : joining);
      return;
    }
    final rebuilding = internalRebuildingBackend && !writeReadback
        ? internalBackendRebuildCompletion?.future ??
              internalSessionRecoveryFuture
        : null;
    if (rebuilding != null) {
      await _refreshHomeAfterRebuild(
        rebuilding,
        only,
        firstBatch: firstBatch,
        judgeFirstBatch: judgeFirstBatch,
      );
      return;
    }
    // 局部重试只推进目标请求修订，保留其他来源和辅助查询的在途归属。
    if (only == null) internalCacheLifecycle.invalidateReads();
    final lifecycleEpoch = internalLifecycleEpoch;
    final (generations, ygdkGeneration) = _beginHomeFeatureReads(features);
    final batchBackend =
        only == null &&
            !writeReadback &&
            internalBackend is HomeRecoveryBatchBackend
        ? internalBackend as HomeRecoveryBatchBackend
        : null;
    final batch = batchBackend?.beginHomeRecoveryBatch();
    if (batch != null) internalHomeRecoveryBatch = batch;
    internalNotify();
    final all = Future.wait<void>([
      ...joining,
      ...features.map((feature) {
        final loading = internalLoadFeature(
          feature,
          generations[feature]!,
          lifecycleEpoch,
          writeReadback: writeReadback,
          ygdkGeneration: feature == FeatureId.ygdk ? ygdkGeneration : null,
        );
        trackVisible(feature, loading);
        return loading;
      }),
    ]);
    final complete = all
        .then<void>((_) {})
        .whenComplete(() => _finishHomeBatch(batchBackend, batch, batchScope));
    if (returnsEarly) {
      unawaited(
        complete.catchError((Object error) {
          if (batchScope.isCurrent)
            internalRecordFailure(error, DiagnosticOperation.read);
        }),
      );
      await Future.wait(visible);
    } else {
      await complete;
    }
  }

  (Map<FeatureId, int>, int?) _beginHomeFeatureReads(List<FeatureId> features) {
    final generations = <FeatureId, int>{
      for (final feature in features) feature: ++internalReadRequestRevision,
    };
    final ygdkGeneration =
        features.contains(FeatureId.ygdk) &&
            internalSnapshots[FeatureId.ygdk]?.readContext?.query == null
        ? ++internalYgdkGeneration
        : null;
    for (final feature in features) {
      final generation = generations[feature]!;
      internalBeginBusinessAttempt(feature, null, generation);
      if (internalSnapshots[feature]?.readContext?.query != null) {
        internalBeginHomeDefault(
          feature,
          FeatureReadContext(requestRevision: generation),
        );
      } else {
        internalFeatureRefreshGenerations[feature] = generation;
        internalBeginFeatureRead(feature, generation, null);
      }
    }
    return (generations, ygdkGeneration);
  }

  Future<void>? _visibleHomeFuture(
    FeatureId feature,
    Future<void> complete, {
    required bool firstBatch,
    required bool judgeFirstBatch,
    required bool allowExamEarly,
  }) {
    final returnsEarly = firstBatch || judgeFirstBatch;
    // 考试随首页主来源启动，完整读取和身份复用批次仍等考试收尾。
    if (!returnsEarly ||
        (firstBatch && feature == FeatureId.exam && !allowExamEarly)) {
      return null;
    }
    final judgeEarly = judgeFirstBatch && feature == FeatureId.judge;
    return firstBatch || judgeEarly
        ? internalPendingFeatureRead(
                feature,
                null,
                firstBatch: true,
                allowActiveFirstBatch: judgeEarly,
              ) ??
              complete
        : complete;
  }

  Future<void> _refreshHomeAfterRebuild(
    Future<void> rebuilding,
    Iterable<FeatureId>? only, {
    required bool firstBatch,
    required bool judgeFirstBatch,
  }) async {
    final localDataGeneration = internalLocalDataGeneration;
    final routeGeneration = internalRoutePolicyGeneration;
    final policy = internalLoginForm.routePolicy;
    final account = internalLocalAccount?.id;
    final username = internalUser?.username;
    // 退出时只解除重试等待，恢复流程继续负责释放迟到的后端。
    final cancelled = internalActiveRecovery?.homeRetryCancelled.future;
    if (cancelled == null) {
      await rebuilding;
    } else {
      await Future.any([rebuilding, cancelled]);
    }
    if (internalDisposed ||
        internalIsSigningOut ||
        internalPhase != AppPhase.home ||
        localDataGeneration != internalLocalDataGeneration ||
        routeGeneration != internalRoutePolicyGeneration ||
        policy != internalLoginForm.routePolicy ||
        account != internalLocalAccount?.id ||
        username != internalUser?.username) {
      return;
    }
    await internalRefreshHome(
      only: only,
      firstBatch: firstBatch,
      judgeFirstBatch: judgeFirstBatch,
    );
  }

  Future<void> _finishHomeBatch(
    HomeRecoveryBatchBackend? backend,
    Future<int>? batch,
    AsyncOperationScope scope,
  ) async {
    if (backend == null || batch == null) return;
    try {
      await backend.endHomeRecoveryBatch(await batch);
    } on Object catch (error) {
      if (scope.isCurrent)
        internalRecordFailure(error, DiagnosticOperation.read);
    } finally {
      if (identical(internalHomeRecoveryBatch, batch))
        internalHomeRecoveryBatch = null;
    }
  }
}
