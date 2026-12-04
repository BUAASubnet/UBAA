import 'dart:async';
import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:meta/meta.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_app/src/controller/read_scheduler.dart';
import 'package:ubaa_app/src/contracts/query.dart';
import 'package:ubaa_app/src/contracts/offline.dart';
import 'package:ubaa_app/src/controller/error_mapper.dart';
import '../../state/models.dart' show HomeSupplementCache, HomeSupplementEntry;
import '../../state/state.dart' show ControllerState;
import '../../state/types.dart' show AppPhase;

part 'day_schedule.dart';
part 'cached_week.dart';

mixin ControllerHomeSources on ControllerState {
  @override
  @internal
  Future<FeatureResult?> internalReadCachedHomeWeek(DateTime now) =>
      _cachedHomeCalendar(this, homeCampusTime(now));
  @override
  @internal
  Future<FeatureResult?> internalReadCachedHomeDay(String date) async {
    final day = homeParseDate(date);
    if (day == null) return null;
    return _liveHomeScheduleDay(this, day) ??
        await _cachedHomeCalendar(this, day, includeCourses: true);
  }

  @internal
  Future<void> internalWaitHomeSchoolCache() async {
    await internalReadCaches.homeSchoolCacheCompletion;
  }

  @internal
  Future<FeatureResult> internalLoadHomeDaySchedule(
    String date, {
    required bool forceRefresh,
  }) => _loadHomeDay(this, date, forceRefresh);

  @internal
  Future<FeatureResult> internalLoadHomeSupplement(
    HomeSupplement source, {
    required bool forceRefresh,
  }) {
    if (internalDisposed ||
        internalReadTransitionBlocked ||
        internalLegacyReadSessionBlocked) {
      return Future.value(internalAcademicTermsConflict());
    }
    if (internalPhase != AppPhase.home) {
      return Future.value(
        FeatureResult.failure(
          UbaaErrorMapper.fromCode(UbaaErrorCode.authenticationRequired),
        ),
      );
    }
    final backend = internalBackend;
    if (backend is! FeatureQueryBackend) {
      return Future.value(
        FeatureResult.failure(
          UbaaErrorMapper.fromCode(UbaaErrorCode.unsupported),
        ),
      );
    }
    final cache = internalReadCaches.homeFor(
      backend,
      internalLifecycleEpoch,
      internalReadCacheEpoch,
    );
    final previous = cache.entries[source];
    // 失败和缺失当前周的结果仍可从教务选项恢复。
    if (previous != null &&
        (previous.pending || (!forceRefresh && previous.result != null))) {
      return previous.completer.future;
    }
    final entry = HomeSupplementEntry();
    cache.entries[source] = entry;
    if (source == HomeSupplement.currentWeek) {
      internalScheduleRefreshAttemptedAt = clock.now();
    }
    unawaited(
      internalFetchHomeSupplement(
        cache,
        entry,
        source,
        backend as FeatureQueryBackend,
        forceRefresh: forceRefresh,
      ),
    );
    return entry.completer.future;
  }

  @internal
  Future<void> internalFetchHomeSupplement(
    HomeSupplementCache cache,
    HomeSupplementEntry entry,
    HomeSupplement source,
    FeatureQueryBackend backend, {
    required bool forceRefresh,
  }) async {
    bool current() =>
        !internalDisposed &&
        internalPhase == AppPhase.home &&
        identical(internalBackend, cache.backend) &&
        internalReadCaches.ownsHome(cache) &&
        cache.lifecycle == internalLifecycleEpoch &&
        cache.epoch == internalReadCacheEpoch &&
        identical(cache.entries[source], entry);
    final feature = switch (source) {
      HomeSupplement.bykcChosen => FeatureId.bykc,
      HomeSupplement.cgyyOrders => FeatureId.cgyy,
      HomeSupplement.currentWeek => FeatureId.schedule,
    };
    try {
      FeatureResult result;
      if (source == HomeSupplement.currentWeek) {
        final terms = await internalLoadAcademicTerms(
          forceRefresh: forceRefresh,
          priority: ReadPriority.home,
        );
        if (!current()) {
          entry.completer.complete(internalAcademicTermsConflict());
          return;
        }
        if (terms.error != null || terms.evidence?.complete == false) {
          entry.completer.complete(terms);
          internalAgendaEpoch++;
          internalNotify();
          return;
        }
        final selected = terms.details
            .map((d) => d.presentation)
            .whereType<TermPresentation>()
            .where((t) => t.selected && t.code.trim().isNotEmpty)
            .toList();
        if (selected.length != 1) {
          entry.completer.complete(
            FeatureResult.empty(resolvedRoute: terms.resolvedRoute),
          );
          internalAgendaEpoch++;
          internalNotify();
          return;
        }
        final term = selected.single.code;
        result = await internalLoadAcademicWeeks(
          term,
          forceRefresh: forceRefresh,
          priority: ReadPriority.home,
        );
        if (result.error == null && result.evidence?.complete != false) {
          if (current()) {
            internalAgendaSchoolScope = (
              accountId: internalLocalAccount?.id ?? internalUser?.username,
              routeGeneration: internalRoutePolicyGeneration,
              term: term,
              route: result.resolvedRoute,
            );
            if (canSaveScheduleSemester) {
              internalPruneScheduleImports();
              // 默认同步一次，失败或取消等待显式刷新，避免重建反复请求。
              if (forceRefresh ||
                  !internalScheduleImports.containsKey(term) ||
                  internalScheduleImports[term]?.status ==
                      ScheduleImportStatus.running) {
                entry.schoolCacheCompletion = internalSaveScheduleSemester(
                  term,
                );
              }
            }
          }
          result = _selectCurrentWeekResult(result, term);
        }
      } else {
        result = await internalScheduleAuxiliaryRead(
          cache.backend,
          feature,
          ReadPriority.home,
          current,
          () => backend.loadFeatureQuery(
            feature,
            FeatureQuery(
              view: source == HomeSupplement.bykcChosen
                  ? FeatureQueryView.bykcChosenCourses
                  : FeatureQueryView.cgyyOrders,
            ),
          ),
        );
      }
      if (!current()) {
        entry.completer.complete(internalAcademicTermsConflict());
        return;
      }
      if (result.error case final error?) {
        entry.completer.complete(
          FeatureResult.failure(
            internalRecordFailure(
              error,
              DiagnosticOperation.read,
              feature: feature,
            ),
          ),
        );
      } else {
        final stable = result.isEmpty
            ? FeatureResult.empty(
                resolvedRoute: result.resolvedRoute,
                pagination: result.pagination,
                overview: result.overview,
                evidence: result.evidence,
              )
            : FeatureResult.success(
                summary: result.summary,
                overview: result.overview,
                evidence: result.evidence,
                details: List.unmodifiable(result.details),
                resolvedRoute: result.resolvedRoute,
                pagination: result.pagination,
              );
        final week =
            source == HomeSupplement.currentWeek &&
                stable.evidence?.complete != false
            ? stable.details.singleOrNull?.presentation
            : null;
        if (source != HomeSupplement.currentWeek || week is WeekPresentation) {
          entry.result = stable;
        }
        entry.completer.complete(stable);
        if (week is WeekPresentation && !canSaveScheduleSemester) {
          entry.schoolCacheCompletion = Future.microtask(
            () => _cacheHomeWeek(
              this,
              week,
              stable.resolvedRoute,
              forceRefresh,
              current,
            ),
          );
        }
        internalAgendaEpoch++;
        internalNotify();
      }
    } on Object catch (error, stackTrace) {
      entry.completer.complete(
        current()
            ? FeatureResult.failure(
                internalRecordFailure(
                  error,
                  DiagnosticOperation.read,
                  feature: feature,
                  stackTrace: stackTrace,
                ),
              )
            : internalAcademicTermsConflict(),
      );
    } finally {
      entry.pending = false;
    }
  }

  @internal
  bool internalIsHomeDefaultCurrent(
    FeatureId feature,
    int generation,
    int lifecycle,
  ) =>
      !internalDisposed &&
      internalLifecycleEpoch == lifecycle &&
      internalHomeDefaults[feature]?.readContext?.requestRevision == generation;

  @internal
  void internalBeginHomeDefault(FeatureId feature, FeatureReadContext context) {
    internalHomeDefaults[feature] = internalHomeDefaults[feature]!.copyWith(
      status: FeatureLoadStatus.loading,
      readContext: context,
      clearError: true,
    );
  }

  @internal
  void internalAcceptHomeDefault(
    FeatureId feature,
    FeatureResult result,
    FeatureReadContext? context,
  ) {
    final previous = internalHomeDefaults[feature]!;
    final error = result.error;
    final transient =
        error?.code == UbaaErrorCode.networkError ||
        error?.code == UbaaErrorCode.timeout ||
        error?.code == UbaaErrorCode.upstreamUnavailable;
    if (error != null &&
        result.evidence == null &&
        result.details.isEmpty &&
        result.overview == null &&
        ((previous.evidence != null) ||
            (transient &&
                previous.updatedAt != null &&
                (previous.details.isNotEmpty || previous.overview != null)))) {
      internalHomeDefaults[feature] = previous.copyWith(
        status: FeatureLoadStatus.stale,
        error: error,
        readContext: context,
      );
      return;
    }
    internalHomeDefaults[feature] = FeatureSnapshot(
      feature: feature,
      status: error != null
          ? (result.evidence != null ||
                    result.details.isNotEmpty ||
                    result.overview != null
                ? FeatureLoadStatus.stale
                : FeatureLoadStatus.failure)
          : result.evidence?.complete == false
          ? FeatureLoadStatus.stale
          : result.isEmpty
          ? FeatureLoadStatus.empty
          : FeatureLoadStatus.success,
      summary: result.summary,
      overview: result.overview,
      details: result.details,
      error: error,
      resolvedRoute: result.resolvedRoute,
      pagination: result.pagination,
      updatedAt: result.evidence?.fetchedAt ?? DateTime.now(),
      evidence: result.evidence,
      readContext: context,
    );
  }
}

FeatureResult _selectCurrentWeekResult(FeatureResult result, String term) {
  final weeks = result.details.where((d) {
    final p = d.presentation;
    if (p is! WeekPresentation || !p.current) return false;
    final start = homeParseDate(p.startDate);
    return start != null && homeWeekOn([p], start, term: term) != null;
  }).toList();
  return weeks.length == 1
      ? FeatureResult.success(
          details: List.unmodifiable(weeks),
          resolvedRoute: result.resolvedRoute,
          evidence: result.evidence,
        )
      : FeatureResult.empty(
          resolvedRoute: result.resolvedRoute,
          evidence: result.evidence,
        );
}
