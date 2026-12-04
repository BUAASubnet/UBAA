import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:meta/meta.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_app/src/controller/read_scheduler.dart';
import 'package:ubaa_app/src/contracts/query.dart';
import 'package:ubaa_app/src/contracts/offline.dart';
import 'package:ubaa_app/src/controller/error_mapper.dart';
import '../../state/models.dart' show AcademicWeekEntry, AcademicWeeksCache;
import '../../state/state.dart' show ControllerState;
import '../../state/types.dart' show AppPhase;

mixin ControllerAcademicWeeks on ControllerState {
  @internal
  UiError? internalWeeksGuard() {
    if (internalDisposed ||
        internalReadTransitionBlocked ||
        internalLegacyReadSessionBlocked) {
      return UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
    }
    if (internalPhase != AppPhase.home) {
      return UbaaErrorMapper.fromCode(UbaaErrorCode.authenticationRequired);
    }
    if (internalBackend is! FeatureQueryBackend) {
      return UbaaErrorMapper.fromCode(UbaaErrorCode.unsupported);
    }
    return null;
  }

  @internal
  bool internalWeeksCurrent(AcademicWeeksCache cache) =>
      internalWeeksGuard() == null &&
      identical(internalReadCaches.weeks, cache) &&
      identical(cache.backend, internalBackend) &&
      cache.lifecycle == internalLifecycleEpoch &&
      cache.epoch == internalReadCacheEpoch;

  @internal
  Future<FeatureResult> internalLoadAcademicWeeks(
    String term, {
    required bool forceRefresh,
    ReadPriority priority = ReadPriority.interactive,
    bool checkLocalCache = true,
  }) {
    if (internalWeeksGuard() case final error?)
      return Future.value(FeatureResult.failure(error));
    if (term.trim().isEmpty) {
      return Future.value(
        FeatureResult.failure(
          UbaaErrorMapper.fromCode(UbaaErrorCode.invalidInput),
        ),
      );
    }
    final previous = internalReadCaches.weeks;
    if (previous != null && internalWeeksCurrent(previous)) {
      final existing = previous.entries[term];
      if (existing != null && (existing.pending || !forceRefresh)) {
        if (existing.pending && existing.demand.promote(priority)) {
          internalReadScheduler.pump();
        }
        return existing.completer.future;
      }
    }
    final cache = internalReadCaches.weeksFor(
      internalBackend,
      internalLifecycleEpoch,
      internalReadCacheEpoch,
      replace: forceRefresh,
    );
    final existing = cache.entries[term];
    if (existing != null && (existing.pending || !forceRefresh)) {
      if (existing.pending && existing.demand.promote(priority)) {
        internalReadScheduler.pump();
      }
      return existing.completer.future;
    }
    final entry = internalReadCaches.beginWeek(cache, term, priority: priority);
    unawaited(
      internalFetchAcademicWeeks(
        cache,
        entry,
        term,
        forceRefresh: forceRefresh,
        checkLocalCache: checkLocalCache,
      ),
    );
    return entry.completer.future;
  }

  @internal
  Future<void> internalFetchAcademicWeeks(
    AcademicWeeksCache cache,
    AcademicWeekEntry entry,
    String term, {
    required bool forceRefresh,
    bool checkLocalCache = true,
  }) async {
    FeatureResult result;
    try {
      final saved =
          !checkLocalCache ||
              forceRefresh ||
              internalBackend is! OfflineQueryBackend ||
              internalLocalAccount == null
          ? null
          : await internalPeekCachedQuery(
              FeatureId.schedule,
              FeatureQuery(view: FeatureQueryView.scheduleWeeks, term: term),
              waitForCache: true,
            );
      if (!internalWeeksCurrent(cache)) {
        result = internalAcademicTermsConflict();
      } else if (saved?.evidence?.complete == true) {
        result = saved!.details.isEmpty
            ? FeatureResult.empty(
                resolvedRoute: saved.resolvedRoute,
                evidence: saved.evidence,
              )
            : FeatureResult.success(
                details: saved.details,
                resolvedRoute: saved.resolvedRoute,
                evidence: saved.evidence,
              );
      } else {
        // 先登记entry再调用backend，同步抛错也不会留下悬空在途状态。
        result = await internalScheduleAuxiliaryRead(
          cache.backend,
          FeatureId.schedule,
          entry.demand.priority,
          () => internalWeeksCurrent(cache),
          () => (cache.backend as FeatureQueryBackend).loadFeatureQuery(
            FeatureId.schedule,
            FeatureQuery(view: FeatureQueryView.scheduleWeeks, term: term),
          ),
          demand: entry.demand,
        );
      }
      if (!internalWeeksCurrent(cache)) {
        result = internalAcademicTermsConflict();
      } else if (result.error case final error?) {
        result = FeatureResult.failure(
          internalRecordFailure(
            error,
            DiagnosticOperation.read,
            feature: FeatureId.schedule,
          ),
        );
      } else {
        result = _freezeAcademicWeekResult(result);
      }
    } on Object catch (error, stackTrace) {
      result = !internalWeeksCurrent(cache)
          ? internalAcademicTermsConflict()
          : FeatureResult.failure(
              internalRecordFailure(
                error,
                DiagnosticOperation.read,
                stackTrace: stackTrace,
                feature: FeatureId.schedule,
              ),
            );
    }
    // 旧 cache 对象的完成只清理自身，不能触及新登录或路线代次的在途请求。
    internalReadCaches.finishWeek(cache, entry, term, result);
    if (result.error == null && result.evidence?.complete != false) {
      internalOnAcademicWeeksLoaded();
    }
  }
}

FeatureResult _freezeAcademicWeekResult(FeatureResult result) => result.isEmpty
    ? FeatureResult.empty(
        resolvedRoute: result.resolvedRoute,
        pagination: result.pagination,
        evidence: result.evidence,
      )
    : FeatureResult.success(
        summary: result.summary,
        resolvedRoute: result.resolvedRoute,
        pagination: result.pagination,
        evidence: result.evidence,
        details: List.unmodifiable(
          result.details.map((detail) {
            final navigation = detail.readNavigation;
            return FeatureDetail(
              title: detail.title,
              subtitle: detail.subtitle,
              fields: List.unmodifiable(detail.fields),
              actions: List.unmodifiable(detail.actions),
              presentation: detail.presentation,
              readNavigation: navigation == null
                  ? null
                  : FeatureReadNavigation(
                      feature: navigation.feature,
                      query: navigation.query.copyWith(
                        judgeKeys: List.unmodifiable(
                          navigation.query.judgeKeys,
                        ),
                      ),
                    ),
            );
          }),
        ),
      );
