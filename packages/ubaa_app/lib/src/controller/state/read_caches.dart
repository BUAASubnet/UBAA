import 'package:ubaa_domain/ubaa_domain.dart';
import '../../contracts/backend.dart';
import 'academic_terms.dart';
import 'models.dart';
import 'read_scope.dart';

/// 内存读取缓存的生命周期所有者；清理与后端重建只调用同一失效入口。
/// 快照是否保留 stale 仍由调用方决定，本类不改变可见页面。
final class ControllerReadCaches {
  final terms = AcademicTermsOwner();
  final gradeTerms = AcademicTermsOwner();
  final examTerms = AcademicTermsOwner();
  HomeSupplementCache? _home;
  GradesReadCache? _grades;
  AcademicWeeksCache? weeks;
  CgyyPurposeCache? purposes;

  bool ownsHome(HomeSupplementCache cache) => identical(_home, cache);

  Future<void>? get homeSchoolCacheCompletion =>
      _home?.entries[HomeSupplement.currentWeek]?.schoolCacheCompletion;

  HomeSupplementCache homeFor(UbaaBackend backend, int lifecycle, int epoch) {
    final existing = _home;
    if (existing != null &&
        identical(existing.backend, backend) &&
        existing.lifecycle == lifecycle &&
        existing.epoch == epoch) {
      return existing;
    }
    return _home = HomeSupplementCache(backend, lifecycle, epoch);
  }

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
    // 磁盘读取期间，强制刷新可能已经交付完整的在线统计。
    return cache.aggregate ??= saved;
  }

  void invalidate() {
    terms.invalidate();
    gradeTerms.invalidate();
    examTerms.invalidate();
    _home = null;
    _grades = null;
    weeks = null;
    purposes = null;
  }
}
