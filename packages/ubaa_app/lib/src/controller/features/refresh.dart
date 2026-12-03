import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:meta/meta.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_app/src/contracts/backend.dart';
import 'package:ubaa_app/src/contracts/progressive.dart';
import 'package:ubaa_app/src/controller/read_scheduler.dart';
import 'package:ubaa_app/src/contracts/query.dart';
import 'package:ubaa_app/src/contracts/offline.dart';
import 'package:ubaa_app/src/contracts/recovery.dart';
import 'package:ubaa_app/src/controller/error_mapper.dart';
import '../reads/judge_projection.dart' show controllerRetainJudgePartial;
import '../state/models.dart'
    show
        ProgressiveScope,
        controllerHomeDefaultFeatures,
        controllerSameJudgeRefreshTarget;
import '../state/state.dart' show AsyncOperationScope, ControllerState;
import '../state/types.dart' show AppPhase, SessionRecoveryStatus;

mixin ControllerRefresh on ControllerState {
  Iterable<FeatureId> get _homeRefreshFeatures {
    final features = controllerHomeDefaultFeatures.where(
      (feature) => featureAudience(feature).matches(accountScope),
    );
    if (!internalUsesWeeklyHomeSchedule) return features;
    return features.where((feature) => feature != FeatureId.schedule);
  }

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

  @internal
  /// 对支持 [FeatureQueryBackend] 的生产实现执行单领域筛选读取。
  ///
  /// 不支持查询的 fake backend 明确报 unsupported，不会在 Dart 端拼接请求。
  Future<void> internalRefreshFeatureQuery(
    FeatureId feature,
    FeatureQuery query, {
    bool writeReadback = false,
  }) async {
    if (internalDisposed || internalClearingBusinessCache) return;
    if (!writeReadback) {
      final pending = internalPendingFeatureRead(feature, query);
      if (pending != null) {
        await pending;
        return;
      }
      // 写后刷新可能仍在后台排队，此时新查询已开始取得自己的读取归属。
      internalWriteRefreshes[feature]?.pageQuerySuperseded = true;
    }
    internalCancelSegmentedReadScopes(feature);
    final switchingQuery =
        internalSnapshots[feature]!.readContext?.hasSameQuery(query) != true;
    // 换学期/视图可复用完整集合；同查询表示明确刷新，继续执行原读取。
    final cachedGrades = feature == FeatureId.grades && switchingQuery
        ? internalCachedGradeQuery(query)
        : null;
    final generation = internalNextFeatureGeneration(feature);
    final weeklySchedule =
        feature == FeatureId.schedule &&
        query.term != null &&
        query.week != null &&
        (query.view == FeatureQueryView.scheduleWeek ||
            query.view == FeatureQueryView.summary);
    final scheduleWeeksQuery =
        feature == FeatureId.schedule &&
        query.view == FeatureQueryView.scheduleWeeks &&
        query.term != null;
    final scheduleTermsQuery =
        feature == FeatureId.schedule &&
        query.view == FeatureQueryView.scheduleTerms;
    final cachedScheduleQuery = weeklySchedule || scheduleWeeksQuery;
    if (!writeReadback && cachedScheduleQuery && switchingQuery) {
      final lifecycle = internalLifecycleEpoch;
      if (weeklySchedule) {
        final shared = await internalReadLiveScheduleWeek(query);
        if (_completeSharedWeek(query, generation, lifecycle, shared)) return;
      }
      final memory = internalReadScheduleCache(query);
      if (memory != null && memory.evidence?.complete == true) {
        _publishCachedWeek(memory, query, generation);
        return;
      }
    }
    if (cachedScheduleQuery && !switchingQuery) {
      internalRemoveScheduleCache(query);
    }
    // 切周先读取完整缓存；其他查询用限时预读保留刷新期间的内容。
    final previous = internalSnapshots[feature]!;
    FeatureSnapshot? seed =
        feature == FeatureId.judge &&
            controllerSameJudgeRefreshTarget(previous.readContext?.query, query)
        ? previous
        : null;
    if (!writeReadback &&
        seed == null &&
        cachedGrades == null &&
        internalBackend is OfflineQueryBackend &&
        internalLocalAccount != null &&
        switchingQuery) {
      final lifecycle = internalLifecycleEpoch;
      seed = await internalPeekCachedQuery(
        feature,
        query,
        waitForCache: cachedScheduleQuery || scheduleTermsQuery,
      );
      if (internalDisposed ||
          lifecycle != internalLifecycleEpoch ||
          generation != internalFeatureRefreshGenerations[feature])
        return;
    }
    if (cachedScheduleQuery && seed?.evidence?.complete == true) {
      _publishCachedWeek(seed!, query, generation);
      return;
    }
    internalBeginBusinessAttempt(feature, query, generation);
    final context = internalBeginFeatureRead(
      feature,
      generation,
      query,
      seed: seed,
    );
    if (internalBackend is! FeatureQueryBackend) {
      internalSnapshots[feature] = internalSnapshots[feature]!.copyWith(
        status: FeatureLoadStatus.failure,
        error: UbaaErrorMapper.fromCode(UbaaErrorCode.unsupported),
      );
      internalNotify();
      return;
    }
    final lifecycleEpoch = internalLifecycleEpoch;
    final ygdkGeneration = feature == FeatureId.ygdk
        ? ++internalYgdkGeneration
        : null;
    internalNotify();
    await internalLoadFeature(
      feature,
      generation,
      lifecycleEpoch,
      query: context.query,
      writeReadback: writeReadback,
      cachedResult: cachedGrades,
      ygdkGeneration: ygdkGeneration,
    );
  }

  void _publishCachedWeek(
    FeatureSnapshot seed,
    FeatureQuery query,
    int generation,
  ) {
    final published = seed.copyWith(
      status: seed.details.isEmpty
          ? FeatureLoadStatus.empty
          : FeatureLoadStatus.success,
      readContext: FeatureReadContext(
        query: query,
        requestRevision: generation,
      ),
    );
    internalSnapshots[FeatureId.schedule] = published;
    internalWriteScheduleCache(query, published);
    internalNotify();
  }

  // 请求已被替换，或已采用共享周课表时，无需继续读取。
  bool _completeSharedWeek(
    FeatureQuery query,
    int generation,
    int lifecycle,
    FeatureResult? shared,
  ) {
    const feature = FeatureId.schedule;
    if (!internalIsFeatureLoadCurrent(feature, generation, lifecycle, null)) {
      return true;
    }
    if (shared == null) return false;
    internalApplyFeatureResultIfCurrent(
      feature,
      shared,
      generation,
      lifecycle,
      readContext: FeatureReadContext(
        query: query,
        requestRevision: generation,
      ),
    );
    internalNotify();
    return true;
  }

  @internal
  FeatureReadContext internalBeginFeatureRead(
    FeatureId feature,
    int generation,
    FeatureQuery? query, {
    FeatureSnapshot? seed,
  }) {
    final context = FeatureReadContext(
      query: query,
      requestRevision: generation,
    );
    final previous = internalSnapshots[feature]!;
    if (query == null) internalBeginHomeDefault(feature, context);
    internalSnapshots[feature] =
        previous.readContext?.hasSameQuery(query) == true
        ? previous.copyWith(
            status: FeatureLoadStatus.loading,
            clearError: true,
            readContext: context,
          )
        : seed != null
        ? seed.copyWith(
            status: FeatureLoadStatus.loading,
            readContext: context,
            clearError: true,
          )
        : FeatureSnapshot(
            feature: feature,
            status: FeatureLoadStatus.loading,
            readContext: context,
          );
    return context;
  }

  @internal
  int internalNextFeatureGeneration(FeatureId feature) {
    final next = ++internalReadRequestRevision;
    internalFeatureRefreshGenerations[feature] = next;
    return next;
  }

  @internal
  Future<void> internalLoadFeature(
    FeatureId feature,
    int generation,
    int lifecycleEpoch, {
    FeatureQuery? query,
    int? ygdkGeneration,
    FeatureResult? cachedResult,
    bool writeReadback = false,
    bool firstBatch = false,
  }) {
    final visible = Completer<void>();
    final all = _loadFeature(
      feature,
      generation,
      lifecycleEpoch,
      query: query,
      ygdkGeneration: ygdkGeneration,
      cachedResult: cachedResult,
      writeReadback: writeReadback,
      visible: visible,
    );
    if (!firstBatch) return all;
    unawaited(
      all.then(
        (_) {
          if (!visible.isCompleted) visible.complete();
        },
        onError: (Object error, StackTrace stack) {
          if (!visible.isCompleted) visible.completeError(error, stack);
        },
      ),
    );
    return visible.future;
  }

  Future<void> _loadFeature(
    FeatureId feature,
    int generation,
    int lifecycleEpoch, {
    FeatureQuery? query,
    int? ygdkGeneration,
    FeatureResult? cachedResult,
    bool writeReadback = false,
    required Completer<void> visible,
  }) async {
    // loading 通知可能同步触发注销或切换路线，发请求前再次核对归属。
    if (!internalIsFeatureLoadCurrent(
          feature,
          generation,
          lifecycleEpoch,
          ygdkGeneration,
        ) &&
        !(query == null &&
            internalIsHomeDefaultCurrent(
              feature,
              generation,
              lifecycleEpoch,
            ))) {
      return;
    }
    final homeDelivery =
        query == null &&
            !writeReadback &&
            controllerHomeDefaultFeatures.contains(feature)
        ? AsyncOperationScope.capture(this)
        : null;
    final scope = ProgressiveScope(
      feature,
      query,
      () =>
          internalIsFeatureLoadCurrent(
            feature,
            generation,
            lifecycleEpoch,
            ygdkGeneration,
          ) ||
          (query == null &&
              internalIsHomeDefaultCurrent(
                feature,
                generation,
                lifecycleEpoch,
              )),
      homeDeliveryCurrent: homeDelivery == null
          ? null
          : () => homeDelivery.isCurrent,
    );
    scope.refreshActiveDetails =
        feature == FeatureId.judge &&
        (internalSchoolPrompt != null ||
            (query?.refreshActiveDetails ?? false) ||
            (query?.fullRefresh ?? false));
    scope.firstResult = visible;
    internalReadScopes.add(scope);
    final home = internalHomeDefaults[feature]!;
    if (feature == FeatureId.judge &&
        query == null &&
        !writeReadback &&
        home.evidence != null &&
        (home.details.any(
              (item) => item.presentation is JudgeAssignmentPresentation,
            ) ||
            (home.details.isEmpty && home.evidence!.complete))) {
      // 自动刷新先交付缓存。主动核验的首批须由新计划交付。
      internalHomeDefaults[feature] = home.copyWith(refining: true);
      if (internalSnapshots[feature]!.readContext?.query == null) {
        internalSnapshots[feature] = internalSnapshots[feature]!.copyWith(
          refining: true,
        );
      }
      if (!scope.refreshActiveDetails) visible.complete();
      internalNotify();
    }
    if (query == null &&
        !writeReadback &&
        !controllerHomeDefaultFeatures.contains(feature)) {
      // 首页来源由首页缓存负责；其余功能的默认读取在这里先补缓存。
      unawaited(
        internalRestoreCachedDefault(
          feature,
          generation,
          lifecycleEpoch,
          ygdkGeneration,
        ),
      );
    }
    if (query != null && !writeReadback) {
      unawaited(
        internalRestoreCachedQuery(
          feature,
          query,
          generation,
          lifecycleEpoch,
          ygdkGeneration,
        ),
      );
    }
    final started = DateTime.now();
    var completed = false;
    UiError? outcome;
    final previous = internalSnapshots[feature]!;
    final hadPreviousData =
        previous.updatedAt != null &&
        (previous.overview != null ||
            previous.details.isNotEmpty ||
            previous.summary?.trim().isNotEmpty == true ||
            previous.evidence != null);
    try {
      if (internalUsesLocalRecovery &&
          !writeReadback &&
          internalBackend is! ProgressiveReadBackend) {
        if (query != null && internalBackend is RequiredSessionBackend) {
          await internalRecoverSession(
            feature: feature,
            refreshHomeAfter: false,
            checkRouteSettings: !internalTargetRecoveryOnly,
          );
          if (internalDisposed || lifecycleEpoch != internalLifecycleEpoch)
            return;
          final status = recoveryStatusFor(feature);
          if (status != SessionRecoveryStatus.ready) {
            if (internalFeatureRecoveryErrors[feature] case final error?)
              throw BackendException.fromUi(error);
            throw BackendException(
              status == SessionRecoveryStatus.unavailable
                  ? UbaaErrorCode.networkError
                  : UbaaErrorCode.authenticationRequired,
            );
          }
        } else {
          await internalRequireReadSession(feature: feature);
        }
        if (internalDisposed || lifecycleEpoch != internalLifecycleEpoch)
          return;
      }
      final rawResult =
          cachedResult ??
          await internalReadScheduledFeature(
            feature,
            query,
            scope,
            writeReadback: writeReadback,
            onBatch: (batch) {
              if (!scope.valid || !scope.canDeliver) return;
              final result = controllerRetainJudgePartial(
                feature,
                query == null
                    ? internalHomeDefaults[feature]!
                    : internalSnapshots[feature]!,
                batch.result,
                pending: true,
              );
              if (query == null &&
                  internalIsHomeDefaultCurrent(
                    feature,
                    generation,
                    lifecycleEpoch,
                  )) {
                internalAcceptHomeDefault(
                  feature,
                  result,
                  FeatureReadContext(requestRevision: generation),
                );
                internalHomeDefaults[feature] = internalHomeDefaults[feature]!
                    .copyWith(
                      status: FeatureLoadStatus.loading,
                      refining: true,
                    );
              }
              if (internalApplyFeatureResultIfCurrent(
                feature,
                result,
                generation,
                lifecycleEpoch,
                ygdkGeneration: ygdkGeneration,
                preservePreviousOnFailure: hadPreviousData,
              )) {
                internalSnapshots[feature] = internalSnapshots[feature]!
                    .copyWith(
                      status: FeatureLoadStatus.loading,
                      refining: true,
                    );
              }
              internalNotify();
              if (!visible.isCompleted) visible.complete();
            },
          );
      // 恢复工厂仍在等待时，会话代次可能还没有变化。
      if (homeDelivery != null && (!scope.valid || !scope.canDeliver)) return;
      final displayed = query == null
          ? internalHomeDefaults[feature]!
          : internalSnapshots[feature]!;
      final result =
          _retainSupersededRead(displayed, rawResult) ??
          controllerRetainJudgePartial(feature, displayed, rawResult);
      completed = true;
      outcome = result.error;
      if (scope.valid &&
          result.error == null &&
          _affectsAgendaOrWidgets(feature, query)) {
        internalAgendaEpoch++;
      }
      if (query == null &&
          internalIsHomeDefaultCurrent(feature, generation, lifecycleEpoch)) {
        internalAcceptHomeDefault(
          feature,
          result,
          FeatureReadContext(requestRevision: generation),
        );
      }
      if (!internalApplyFeatureResultIfCurrent(
        feature,
        result,
        generation,
        lifecycleEpoch,
        ygdkGeneration: ygdkGeneration,
        preservePreviousOnFailure: hadPreviousData,
      )) {
        internalNotify();
        return;
      }
      _updateReadCaches(feature, query, result, fresh: cachedResult == null);
      await internalRecordFeature(
        feature,
        success:
            result.error == null &&
            !result.isEmpty &&
            result.evidence?.complete != false,
        empty: result.isEmpty && result.evidence?.complete != false,
        error: internalSnapshots[feature]!.error,
        route: result.resolvedRoute,
        latency: DateTime.now().difference(started),
      );
    } on Object catch (error, stackTrace) {
      if (error is ReadCancelled ||
          (homeDelivery != null && (!scope.valid || !scope.canDeliver))) {
        return;
      }
      final featureCurrent = internalIsFeatureLoadCurrent(
        feature,
        generation,
        lifecycleEpoch,
        ygdkGeneration,
      );
      final homeCurrent =
          query == null &&
          internalIsHomeDefaultCurrent(feature, generation, lifecycleEpoch);
      if (!featureCurrent && !homeCurrent) return;
      if (error is BackendException && error.accountMismatch) {
        await internalRejectMismatchedAccount();
        return;
      }
      outcome = await _recordFeatureLoadError(
        feature,
        query,
        error,
        stackTrace,
        generation: generation,
        started: started,
        state: (
          feature: featureCurrent,
          home: homeCurrent,
          hadPreviousData: hadPreviousData,
        ),
      );
      completed = true;
    } finally {
      _finishFeatureLoad(
        scope,
        generation,
        lifecycleEpoch,
        completed: completed && scope.canDeliver,
        writeReadback: writeReadback,
        outcome: outcome,
      );
    }
    internalNotify();
  }

  Future<UiError> _recordFeatureLoadError(
    FeatureId feature,
    FeatureQuery? query,
    Object error,
    StackTrace stackTrace, {
    required int generation,
    required DateTime started,
    required ({bool feature, bool home, bool hadPreviousData}) state,
  }) async {
    final latency = DateTime.now().difference(started);
    final uiError = internalRecordFailure(
      error,
      DiagnosticOperation.read,
      stackTrace: stackTrace,
      feature: feature,
      latency: latency,
    );
    if (state.home) {
      internalAcceptHomeDefault(
        feature,
        FeatureResult.failure(uiError),
        FeatureReadContext(requestRevision: generation),
      );
    }
    if (state.feature) {
      internalSnapshots[feature] = internalSnapshots[feature]!.copyWith(
        status:
            (state.hadPreviousData ||
                internalSnapshots[feature]!.evidence != null)
            ? FeatureLoadStatus.stale
            : FeatureLoadStatus.failure,
        error: uiError,
      );
    }
    if (state.feature && feature == FeatureId.grades) {
      internalRememberGradeResult(FeatureResult.failure(uiError), query);
    }
    await internalRecordFeature(
      feature,
      error: uiError,
      stackTrace: stackTrace,
      latency: latency,
    );
    return uiError;
  }

  void _updateReadCaches(
    FeatureId feature,
    FeatureQuery? query,
    FeatureResult result, {
    required bool fresh,
  }) {
    if (feature == FeatureId.grades) {
      internalRememberGradeResult(result, query, fresh: fresh);
      return;
    }
    if (feature != FeatureId.schedule ||
        query == null ||
        result.error != null ||
        result.evidence?.complete == false) {
      return;
    }
    final cacheableScheduleQuery =
        (query.term != null &&
            query.week != null &&
            (query.view == FeatureQueryView.scheduleWeek ||
                query.view == FeatureQueryView.summary)) ||
        (query.view == FeatureQueryView.scheduleWeeks && query.term != null);
    if (cacheableScheduleQuery &&
        result.evidence?.complete == true &&
        result.evidence?.cacheFailure == null) {
      final current = internalSnapshots[FeatureId.schedule];
      if (current != null && current.readContext?.hasSameQuery(query) == true) {
        internalWriteScheduleCache(query, current);
      }
    }
    if (query.week == null ||
        query.term == null ||
        result.evidence?.origin == DataOrigin.persisted) {
      return;
    }
    final live = internalCurrentHomeCache?.liveWeek;
    if (result.evidence?.savedForOffline == true) {
      internalInvalidateHomeSchedule();
    } else if (live != null &&
        live.week.responseTerm == query.term &&
        live.week.number == query.week) {
      internalInvalidateHomeSchedule(
        liveWeek: (week: live.week, schedule: result),
      );
    }
  }

  void _finishFeatureLoad(
    ProgressiveScope scope,
    int generation,
    int lifecycleEpoch, {
    required bool completed,
    required bool writeReadback,
    required UiError? outcome,
  }) {
    if (completed && scope.valid) {
      // 写后核对本身不提示，明确加入该读取的用户操作仍接收拒绝结果。
      if (!writeReadback) internalReportSchoolRejection(outcome);
      for (final report in scope.joinedSchoolPrompts) {
        report(outcome);
      }
    }
    if (completed && scope.valid && !writeReadback) {
      internalFinishBusinessAttempt(
        scope.feature,
        scope.query,
        generation,
        lifecycleEpoch,
        outcome,
      );
    }
    scope.cancel();
    internalReadScopes.remove(scope);
    if (!scope.completion.isCompleted) scope.completion.complete();
    if (!scope.firstResult.isCompleted) scope.firstResult.complete();
    internalSyncRecoveryRetries();
    if (scope.homeDeliveryCurrent != null && !completed && !internalDisposed) {
      _settleAbandonedFeatureLoad(scope, generation);
    }
  }

  void _settleAbandonedFeatureLoad(ProgressiveScope scope, int generation) {
    FeatureSnapshot settle(FeatureSnapshot snapshot) {
      if (snapshot.status != FeatureLoadStatus.loading ||
          snapshot.readContext?.requestRevision != generation) {
        return snapshot;
      }
      final hasContent =
          snapshot.details.isNotEmpty ||
          snapshot.overview != null ||
          snapshot.evidence != null ||
          snapshot.summary?.isNotEmpty == true;
      return snapshot.copyWith(
        status: hasContent ? FeatureLoadStatus.stale : FeatureLoadStatus.idle,
        details: readonlyFeatureDetails(snapshot.details),
        overview: readonlyFeatureOverview(snapshot.overview),
      );
    }

    final home = internalHomeDefaults[scope.feature]!;
    final snapshot = internalSnapshots[scope.feature]!;
    final nextHome = settle(home);
    final nextSnapshot = settle(snapshot);
    if (identical(home, nextHome) && identical(snapshot, nextSnapshot)) return;
    internalHomeDefaults[scope.feature] = nextHome;
    internalSnapshots[scope.feature] = nextSnapshot;
    internalNotify();
  }

  @internal
  bool internalApplyFeatureResultIfCurrent(
    FeatureId feature,
    FeatureResult result,
    int generation,
    int lifecycleEpoch, {
    int? ygdkGeneration,
    FeatureReadContext? readContext,
    bool preservePreviousOnFailure = false,
  }) {
    if (!internalIsFeatureLoadCurrent(
      feature,
      generation,
      lifecycleEpoch,
      ygdkGeneration,
    )) {
      return false;
    }
    // 已保存的只读内容不因读取失败消失；身份不符由独立边界清空。
    if (result.error != null &&
        result.evidence == null &&
        result.details.isEmpty &&
        result.overview == null &&
        ((internalSnapshots[feature]!.evidence != null) ||
            (preservePreviousOnFailure &&
                (result.error?.code == UbaaErrorCode.networkError ||
                    result.error?.code == UbaaErrorCode.timeout ||
                    result.error?.code ==
                        UbaaErrorCode.upstreamUnavailable)))) {
      internalSnapshots[feature] = internalSnapshots[feature]!.copyWith(
        status: FeatureLoadStatus.stale,
        error: internalRecordFailure(
          result.error!,
          DiagnosticOperation.read,
          feature: feature,
        ),
      );
      return true;
    }
    final status = result.error != null
        ? (result.evidence != null ||
                  result.details.isNotEmpty ||
                  result.overview != null
              ? FeatureLoadStatus.stale
              : FeatureLoadStatus.failure)
        : result.evidence?.complete == false
        ? FeatureLoadStatus.stale
        : result.isEmpty
        ? FeatureLoadStatus.empty
        : FeatureLoadStatus.success;
    internalSnapshots[feature] = internalSnapshots[feature]!.copyWith(
      status: status,
      readContext:
          readContext ??
          internalSnapshots[feature]!.readContext ??
          FeatureReadContext(requestRevision: generation),
      overview: result.overview,
      clearOverview: result.overview == null,
      summary: result.summary,
      details: result.details,
      error: result.error == null
          ? null
          : internalRecordFailure(
              result.error!,
              DiagnosticOperation.read,
              feature: feature,
            ),
      resolvedRoute: result.resolvedRoute,
      pagination: result.pagination,
      updatedAt: result.evidence?.fetchedAt ?? DateTime.now(),
      evidence: result.evidence,
      clearEvidence: result.evidence == null,
      clearError: result.error == null,
      clearSummary: result.summary == null,
      clearDetails: result.details.isEmpty,
      clearResolvedRoute: result.resolvedRoute == null,
      clearPagination: result.pagination == null,
    );
    return true;
  }

  @internal
  bool internalIsFeatureLoadCurrent(
    FeatureId feature,
    int generation,
    int lifecycleEpoch,
    int? ygdkGeneration,
  ) =>
      !internalDisposed &&
      lifecycleEpoch == internalLifecycleEpoch &&
      generation == internalFeatureRefreshGenerations[feature] &&
      (feature != FeatureId.ygdk || ygdkGeneration == internalYgdkGeneration);

  @internal
  void internalResetFeatureSnapshots({bool advanceLifecycle = true}) {
    internalClearWriteReadbacks();
    internalProfileDisplay = null;
    internalProfileFailureEpoch = -1;
    internalFeatureRecoveryStates.clear();
    internalFeatureRecoveryErrors.clear();
    internalRecoveredRoute = null;
    internalCacheLifecycle.invalidateReads();
    if (advanceLifecycle) internalSessionLifecycle.invalidate();
    internalYgdkGeneration++;
    internalWriteCoordinator.invalidate();
    internalYgdkReadbackState = const YgdkReadbackState.empty();
    for (final feature in FeatureId.values) {
      internalSnapshots[feature] = FeatureSnapshot(feature: feature);
      internalHomeDefaults[feature] = FeatureSnapshot(feature: feature);
    }
  }
}

bool _affectsAgendaOrWidgets(
  FeatureId feature,
  FeatureQuery? query,
) => switch (feature) {
  FeatureId.grades ||
  FeatureId.classroom ||
  FeatureId.libbook ||
  FeatureId.evaluation => false,
  FeatureId.schedule =>
    query == null || query.view != FeatureQueryView.scheduleTerms,
  FeatureId.exam =>
    query == null ||
        query.view == FeatureQueryView.summary ||
        query.view == FeatureQueryView.examArranged ||
        query.view == FeatureQueryView.examNotArranged,
  FeatureId.bykc =>
    query == null || query.view == FeatureQueryView.bykcChosenCourses,
  FeatureId.cgyy => query == null || query.view == FeatureQueryView.cgyyOrders,
  FeatureId.judge =>
    query == null ||
        query.view == FeatureQueryView.summary ||
        (query.view == FeatureQueryView.judgeDetail && !query.includeExpired),
  FeatureId.signin =>
    query == null ||
        query.view == FeatureQueryView.summary ||
        query.view == FeatureQueryView.signinPending ||
        query.view == FeatureQueryView.signinCompleted,
  FeatureId.spoc ||
  FeatureId.ygdk => query == null || query.view == FeatureQueryView.summary,
};

/// 没有可交付的完整结果时保留同一查询已经显示的只读内容。
FeatureResult? _retainSupersededRead(
  FeatureSnapshot previous,
  FeatureResult result,
) {
  final evidence = result.evidence;
  final prior = previous.evidence;
  if (result.error != null ||
      evidence == null ||
      evidence.cacheFailure != CacheMaintenanceFailure.superseded ||
      evidence.complete ||
      evidence.origin == DataOrigin.persisted ||
      result.details.isNotEmpty ||
      result.overview != null ||
      prior == null ||
      prior.accountId != evidence.accountId ||
      (evidence.scopeDate != null && evidence.scopeDate != prior.scopeDate)) {
    return null;
  }
  final retained = DataEvidence(
    accountId: prior.accountId,
    origin: prior.origin,
    fetchedAt: prior.fetchedAt,
    complete: false,
    savedForOffline: prior.savedForOffline,
    scopeDate: prior.scopeDate,
    cacheFailure: evidence.cacheFailure,
  );
  return FeatureResult.success(
    summary: previous.summary,
    overview: previous.overview,
    details: readonlyFeatureDetails(previous.details),
    resolvedRoute: previous.resolvedRoute,
    pagination: previous.pagination,
    evidence: retained,
  );
}
