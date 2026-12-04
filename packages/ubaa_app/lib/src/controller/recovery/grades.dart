import 'package:flutter/foundation.dart';
import 'package:meta/meta.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_app/src/contracts/offline.dart';
import 'package:ubaa_app/src/presentation/grades.dart';
import '../state/state.dart' show ControllerState;
import '../state/types.dart' show AppPhase;

mixin ControllerOfflineGrades on ControllerState {
  @internal
  Future<GradesAggregate> internalLoadGradesWithCache({
    required bool forceRefresh,
    void Function(GradesAggregate)? onProgress,
  }) async {
    final backend = internalBackend, account = internalLocalAccount;
    final lifecycle = internalLifecycleEpoch, epoch = internalReadCacheEpoch;
    final policy = internalLoginForm.routePolicy;
    bool current() =>
        !internalDisposed &&
        !internalIsSigningOut &&
        !internalClearingBusinessCache &&
        internalPhase == AppPhase.home &&
        identical(backend, internalBackend) &&
        internalLocalAccount?.id == account?.id &&
        lifecycle == internalLifecycleEpoch &&
        epoch == internalReadCacheEpoch &&
        policy == internalLoginForm.routePolicy;
    if (!current())
      return GradesAggregate(error: internalAcademicTermsConflict().error);
    final memory = internalReadCaches.currentGradeAggregate;
    if (!forceRefresh && memory != null) {
      onProgress?.call(memory);
      return memory;
    }
    final saved = account != null && backend is OfflineQueryBackend
        ? await internalReadLocalGrades(
            backend as OfflineQueryBackend,
            account,
            policy,
            current,
          )
        : null;
    if (!current())
      return GradesAggregate(error: internalAcademicTermsConflict().error);
    if (saved != null) {
      if (!forceRefresh && saved.isComplete) {
        final selected = internalReadCaches.seedGrades(
          internalCaptureReadScope,
          saved,
        );
        onProgress?.call(selected);
        return selected;
      }
      onProgress?.call(saved);
    }
    final result = await internalLoadAllGrades(forceRefresh: forceRefresh);
    if (!current())
      return GradesAggregate(error: internalAcademicTermsConflict().error);
    if (result.isComplete) return result;
    if (saved == null) return result;
    if (result.terms.isEmpty)
      return GradesAggregate(
        coreStatistics: saved.coreStatistics,
        currentTermCode: saved.currentTermCode,
        terms: saved.terms,
        termsEvidence: saved.termsEvidence,
        error: result.error,
      );
    final old = {for (final term in saved.terms) term.code: term};
    return GradesAggregate(
      termsEvidence: result.termsEvidence,
      currentTermCode: result.currentTermCode,
      error:
          result.error ??
          result.terms
              .map((term) => term.result.error)
              .whereType<UiError>()
              .firstOrNull,
      terms: List.unmodifiable(
        result.terms.map((term) {
          final previous = old[term.code];
          return term.overview == null &&
                  previous?.overview != null &&
                  (term.resolvedRoute == null ||
                      term.resolvedRoute == previous!.resolvedRoute)
              ? previous!
              : term;
        }),
      ),
    );
  }

  @internal
  Future<GradesAggregate?> internalReadLocalGrades(
    OfflineQueryBackend backend,
    LocalAccount account,
    RoutePolicy policy,
    bool Function() current,
  ) async {
    Future<FeatureResult?> read(FeatureId feature, FeatureQuery query) async {
      if (!current()) return null;
      OfflineQueryRead read;
      try {
        read = await backend.readCachedQuery(feature, query, policy);
      } on Object catch (error, stackTrace) {
        if (current())
          internalLocalCacheError = internalRecordFailure(
            error,
            DiagnosticOperation.read,
            feature: feature,
            stackTrace: stackTrace,
          );
        return null;
      }
      if (!current()) return null;
      if (read.error != null)
        internalLocalCacheError = internalRecordFailure(
          read.error!,
          DiagnosticOperation.read,
          feature: feature,
        );
      final value = read.projection;
      if (value == null ||
          value.accountId != account.id ||
          value.feature != feature ||
          !value.readContext.hasSameQuery(query) ||
          (policy == RoutePolicy.direct &&
              value.route != ConnectionMode.direct) ||
          (policy == RoutePolicy.webvpn &&
              value.route != ConnectionMode.webvpn))
        return null;
      final snapshot = value.toSnapshot();
      return FeatureResult.success(
        details: snapshot.details,
        overview: snapshot.overview,
        evidence: snapshot.evidence,
        resolvedRoute: snapshot.resolvedRoute,
      );
    }

    try {
      await internalOfflineOpenFuture;
      final initialReads = await Future.wait([
        read(
          FeatureId.grades,
          const FeatureQuery(view: FeatureQueryView.gradesOverview),
        ),
        read(
          FeatureId.schedule,
          const FeatureQuery(view: FeatureQueryView.scheduleTerms),
        ),
      ]);
      final all = initialReads[0];
      final options = initialReads[1];
      if (all?.overview case final GraduateGradesOverview overview) {
        return projectGraduateAggregate(
          overview,
          all!.resolvedRoute,
          evidence: all.evidence,
          currentTermCode: gradeCurrentTermCode(options?.details ?? const []),
        );
      }
      if (options == null || !current()) return null;
      final terms = <String, String>{};
      for (final detail in options.details) {
        final term = detail.presentation;
        if (term is TermPresentation && term.code.trim().isNotEmpty)
          terms.putIfAbsent(term.code, () => detail.title);
      }
      final entries = terms.entries.toList();
      final termResults = entries.isEmpty
          ? const <FeatureResult?>[]
          : await Future.wait([
              for (final term in entries)
                read(FeatureId.grades, FeatureQuery(term: term.key)),
            ]);
      final values = <GradeTermRead>[
        for (var i = 0; i < entries.length; i++)
          _toGradeTermRead(entries[i].key, entries[i].value, termResults[i]),
      ];
      if (!current()) return null;
      return GradesAggregate(
        terms: List.unmodifiable(values),
        termsEvidence: options.evidence,
        currentTermCode: gradeCurrentTermCode(options.details),
      );
    } on Object catch (error, stackTrace) {
      if (current())
        internalLocalCacheError = internalRecordFailure(
          error,
          DiagnosticOperation.read,
          feature: FeatureId.grades,
          stackTrace: stackTrace,
        );
      return null;
    }
  }

  GradeTermRead _toGradeTermRead(
    String code,
    String name,
    FeatureResult? cached,
  ) {
    final overview = cached?.overview;
    final valid =
        overview is GradesTermOverview &&
        overview.requestTerm == code &&
        overview.termCode == code;
    return GradeTermRead(
      code: code,
      name: name,
      result: !valid
          ? FeatureResult.failure(
              const UiError(
                code: UbaaErrorCode.unsupported,
                title: '学期尚未保存',
                message: '连接后可读取此学期成绩。',
              ),
            )
          : projectGrades(
              overview,
              FeatureQueryView.summary,
              cached!.resolvedRoute,
              evidence: cached.evidence,
            ),
    );
  }
}
