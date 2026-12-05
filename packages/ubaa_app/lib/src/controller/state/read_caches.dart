import 'package:ubaa_domain/ubaa_domain.dart';
import '../../contracts/backend.dart';
import '../read_scheduler.dart';
import 'academic_terms.dart';
import 'models.dart';
import 'read_scope.dart';

/// 内存读取缓存的生命周期所有者；清理与后端重建只调用同一失效入口。
/// 快照是否保留 stale 仍由调用方决定，本类不改变可见页面。
final class ControllerReadCaches {
  final _terms = AcademicTermsOwner();
  final _gradeTerms = AcademicTermsOwner();
  final _examTerms = AcademicTermsOwner();
  HomeSupplementCache? _home;
  GradesReadCache? _grades;
  AcademicWeeksCache? _weeks;
  CgyyPurposeCache? _purposes;
  AcademicWeeksCache? get weeks => _weeks;
  CgyyPurposeCache? get purposes => _purposes;

  String? currentTermCode(FeatureId feature, ReadScope scope) =>
      _ownerFor(feature).currentTermCode(scope);

  Future<FeatureResult> loadTerms({
    required FeatureId feature,
    required ReadScope scope,
    required bool forceRefresh,
    required ReadPriority priority,
    required Future<FeatureResult> Function(bool Function(), ReadDemand) fetch,
    required FeatureResult Function() conflict,
    required void Function() pump,
  }) => _ownerFor(feature).load(
    scope: scope,
    forceRefresh: forceRefresh,
    priority: priority,
    fetch: fetch,
    conflict: conflict,
    pump: pump,
  );

  AcademicTermsOwner _ownerFor(FeatureId feature) => switch (feature) {
    FeatureId.grades => _gradeTerms,
    FeatureId.exam => _examTerms,
    FeatureId.schedule ||
    FeatureId.bykc ||
    FeatureId.classroom ||
    FeatureId.spoc ||
    FeatureId.judge ||
    FeatureId.libbook ||
    FeatureId.signin ||
    FeatureId.cgyy ||
    FeatureId.hangzhouCgyy ||
    FeatureId.ygdk ||
    FeatureId.evaluation => _terms,
  };

  AcademicWeeksCache weeksFor(
    UbaaBackend backend,
    int lifecycle,
    int epoch, {
    bool replace = false,
  }) {
    final existing = _weeks;
    if (!replace &&
        existing != null &&
        identical(existing.backend, backend) &&
        existing.lifecycle == lifecycle &&
        existing.epoch == epoch)
      return existing;
    return _weeks = AcademicWeeksCache(backend, lifecycle, epoch);
  }

  AcademicWeekEntry beginWeek(
    AcademicWeeksCache cache,
    String term, {
    ReadPriority priority = ReadPriority.interactive,
  }) {
    final entry = AcademicWeekEntry(priority);
    cache.entries[term] = entry;
    return entry;
  }

  void finishWeek(
    AcademicWeeksCache cache,
    AcademicWeekEntry entry,
    String term,
    FeatureResult result,
  ) {
    entry.pending = false;
    if (result.error != null && identical(cache.entries[term], entry))
      cache.entries.remove(term);
    entry.completer.complete(result);
  }

  CgyyPurposeCache purposesFor(
    UbaaBackend backend,
    int lifecycle,
    int epoch, {
    bool replace = false,
  }) {
    final existing = _purposes;
    if (!replace &&
        existing != null &&
        identical(existing.backend, backend) &&
        existing.lifecycle == lifecycle &&
        existing.epoch == epoch)
      return existing;
    return _purposes = CgyyPurposeCache(backend, lifecycle, epoch);
  }

  void finishPurposes(CgyyPurposeCache cache, FeatureResult result) {
    cache.pending = false;
    if (result.error != null && identical(_purposes, cache)) _purposes = null;
    cache.completer.complete(result);
  }

  bool ownsHome(HomeSupplementCache cache) => identical(_home, cache);

  Future<void>? get homeSchoolCacheCompletion =>
      _home?.entries[HomeSupplement.currentWeek]?.schoolCacheCompletion;

  HomeSupplementCache? currentHome(
    UbaaBackend backend,
    int lifecycle,
    int epoch,
  ) {
    final existing = _home;
    if (existing != null &&
        identical(existing.backend, backend) &&
        existing.lifecycle == lifecycle &&
        existing.epoch == epoch) {
      return existing;
    }
    return null;
  }

  HomeSupplementCache homeFor(UbaaBackend backend, int lifecycle, int epoch) =>
      currentHome(backend, lifecycle, epoch) ??
      (_home = HomeSupplementCache(backend, lifecycle, epoch));

  GradesReadCache? get currentGrades {
    final cache = _grades;
    return cache != null && cache.scope.isCurrent ? cache : null;
  }

  GradesAggregate? get currentGradeAggregate => currentGrades?.aggregate;

  GradesReadCache gradesFor(
    ReadScope Function() captureScope, {
    bool replaceAuthenticationFailure = false,
  }) {
    final cache = currentGrades;
    if (cache != null &&
        (!replaceAuthenticationFailure || cache.authenticationError == null)) {
      return cache;
    }
    return _grades = GradesReadCache(captureScope());
  }

  GradesAggregate seedGrades(
    ReadScope Function() captureScope,
    GradesAggregate saved,
  ) {
    final cache = gradesFor(captureScope);
    final existing = cache.aggregate;
    if (existing == null || _shouldReplaceGrades(existing, saved)) {
      cache.aggregate = saved;
    }
    return cache.aggregate!;
  }

  bool _shouldReplaceGrades(GradesAggregate existing, GradesAggregate saved) {
    if (existing.isComplete &&
        _gradesEvidence(
          existing,
        ).every((value) => value.origin == DataOrigin.online)) {
      return false;
    }
    final currentAt = _gradesFetchedAt(existing);
    final savedAt = _gradesFetchedAt(saved);
    return savedAt != null && (currentAt == null || savedAt.isAfter(currentAt));
  }

  Iterable<DataEvidence> _gradesEvidence(GradesAggregate value) sync* {
    if (value.termsEvidence case final evidence?) yield evidence;
    for (final term in value.terms) {
      if (term.result.evidence case final evidence?) yield evidence;
    }
  }

  DateTime? _gradesFetchedAt(GradesAggregate value) {
    DateTime? latest;
    for (final evidence in _gradesEvidence(value)) {
      if (latest == null || evidence.fetchedAt.isAfter(latest)) {
        latest = evidence.fetchedAt;
      }
    }
    return latest;
  }

  void invalidate() {
    _terms.invalidate();
    _gradeTerms.invalidate();
    _examTerms.invalidate();
    _home = null;
    _grades = null;
    _weeks = null;
    _purposes = null;
  }
}
