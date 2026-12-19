import 'package:ubaa_domain/ubaa_domain.dart';

import 'resource_keys.dart';
import 'resource_store.dart';

final class FeatureTargets {
  const FeatureTargets(this._store, this._now);
  final ResourceStore _store;
  final DateTime Function() _now;

  CoreSlotId? landing(FeatureId feature) => switch (feature) {
    FeatureId.schedule => CoreSlotId.scheduleToday,
    FeatureId.exam => CoreSlotId.exams,
    FeatureId.grades => CoreSlotId.grades,
    FeatureId.bykc => null,
    FeatureId.cgyy || FeatureId.hangzhouCgyy => null,
    FeatureId.spoc => CoreSlotId.spocAssignments,
    FeatureId.judge => CoreSlotId.judgeSummaries,
    FeatureId.ygdk => CoreSlotId.ygdk,
    FeatureId.evaluation => CoreSlotId.evaluation,
    FeatureId.signin => CoreSlotId.signinToday,
    FeatureId.libbook || FeatureId.classroom => null,
  };

  static String _formatExplicitDate(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  (CoreSlotId?, DynamicResourceKey?) resolve(
    FeatureId feature,
    FeatureQuery query,
  ) {
    // 显式日历选日直接使用选中的年月日，避免 UTC+9..+14 换算至东八区时出现 -1 天偏移。
    final today = query.date != null
        ? _formatExplicitDate(query.date!)
        : homeDateKey(homeCampusTime(_now()));
    return switch (feature) {
      FeatureId.schedule => _resolveScheduleTarget(query),
      FeatureId.exam => _resolveExamTarget(query),
      FeatureId.grades => _resolveGradesTarget(query),
      FeatureId.bykc => _resolveBykcTarget(query),
      FeatureId.cgyy ||
      FeatureId.hangzhouCgyy => _resolveCgyyTarget(feature, query, today),
      FeatureId.libbook => _resolveLibbookTarget(query, today),
      FeatureId.classroom => (
        null,
        ClassroomsKey(campus: query.campus ?? 1, date: today),
      ),
      FeatureId.spoc =>
        query.assignmentId != null
            ? (null, SpocDetailKey(query.assignmentId!))
            : (CoreSlotId.spocAssignments, null),
      FeatureId.judge =>
        query.courseId != null && query.assignmentId != null
            ? (
                null,
                JudgeDetailKey(
                  courseId: query.courseId!,
                  assignmentId: query.assignmentId!,
                ),
              )
            : (query.includeExpired
                  ? (null, const JudgeSummariesKey(includeExpired: true))
                  : (CoreSlotId.judgeSummaries, null)),
      FeatureId.ygdk => _resolveYgdkTarget(query),
      FeatureId.evaluation => (CoreSlotId.evaluation, null),
      FeatureId.signin => (CoreSlotId.signinToday, null),
    };
  }

  (CoreSlotId?, DynamicResourceKey?) _resolveScheduleTarget(
    FeatureQuery query,
  ) {
    if (query.view == FeatureQueryView.scheduleTerms) {
      return (CoreSlotId.scheduleTerms, null);
    }
    if (query.view == FeatureQueryView.scheduleWeeks) {
      final term = query.term?.trim();
      if (term != null && term.isNotEmpty) {
        return (null, ScheduleWeeksKey(term));
      }
      return (CoreSlotId.scheduleWeeks, null);
    }
    if (query.view == FeatureQueryView.scheduleWeek &&
        query.term != null &&
        query.week != null) {
      if (_isSharedCurrentScheduleWeek(query.term!, query.week!)) {
        return (CoreSlotId.scheduleWeek, null);
      }
      return (null, ScheduleWeekKey(term: query.term!, week: query.week!));
    }
    return (CoreSlotId.scheduleToday, null);
  }

  bool _isSharedCurrentScheduleWeek(String term, int week) {
    final slot = _store.scheduleWeek.value;
    if (!slot.hasData && !slot.isBusy) return false;
    final terms = _store.scheduleTerms.value.data;
    final selectedTerms = terms?.details
        .map((d) => d.presentation)
        .whereType<TermPresentation>()
        .where((t) => t.selected)
        .toList(growable: false);
    if (selectedTerms == null ||
        selectedTerms.length != 1 ||
        selectedTerms.single.code != term) {
      return false;
    }
    final weeks =
        _store.dynamicSlot<FeatureResult>(ScheduleWeeksKey(term)).value.data ??
        _store.scheduleWeeks.value.data;
    final currentWeeks = weeks?.details
        .map((d) => d.presentation)
        .whereType<WeekPresentation>()
        .where((w) => w.current)
        .toList(growable: false);
    return currentWeeks != null &&
        currentWeeks.length == 1 &&
        currentWeeks.single.number == week;
  }

  (CoreSlotId?, DynamicResourceKey?) _resolveExamTarget(FeatureQuery query) {
    if (query.view == FeatureQueryView.examTerms) {
      return (CoreSlotId.examTerms, null);
    }
    if (query.term != null) {
      return (null, ExamArrangementKey(query.term!));
    }
    return (CoreSlotId.exams, null);
  }

  (CoreSlotId?, DynamicResourceKey?) _resolveGradesTarget(FeatureQuery query) {
    if (query.view == FeatureQueryView.gradesTerms) {
      return (CoreSlotId.scheduleTerms, null);
    }
    if (query.view == FeatureQueryView.gradesOverview) {
      return (null, const GradesOverviewKey());
    }
    if (query.term != null) {
      return (null, GradesTermKey(query.term!));
    }
    return (CoreSlotId.grades, null);
  }

  (CoreSlotId?, DynamicResourceKey?) _resolveBykcTarget(FeatureQuery query) {
    if (query.view == FeatureQueryView.bykcStatistics) {
      return (null, const BykcStatisticsKey());
    }
    if (query.view == FeatureQueryView.bykcProfile) {
      return (null, const BykcProfileKey());
    }
    if (query.view == FeatureQueryView.bykcChosenCourses) {
      if (query.courseId != null) {
        return (null, BykcChosenDetailKey(int.tryParse(query.courseId!) ?? 0));
      }
      return (CoreSlotId.bykcChosen, null);
    }
    if (query.courseId != null) {
      return (
        null,
        BykcCourseDetailKey(
          courseId: int.tryParse(query.courseId!) ?? 0,
          full: query.view == FeatureQueryView.bykcDetail,
        ),
      );
    }
    return (
      null,
      BykcCoursesKey(
        page: query.page <= 0 ? 1 : query.page,
        size: query.size <= 0 ? 8 : query.size,
        all: true,
      ),
    );
  }

  (CoreSlotId?, DynamicResourceKey?) _resolveCgyyTarget(
    FeatureId feature,
    FeatureQuery query,
    String today,
  ) {
    final hangzhou = feature == FeatureId.hangzhouCgyy;
    if (query.view == FeatureQueryView.summary) {
      return (null, CgyySitesKey(hangzhou: hangzhou));
    }
    if (query.view == FeatureQueryView.cgyyDayInfo) {
      return (
        null,
        CgyyDayKey(siteId: query.siteId ?? 0, date: today, hangzhou: hangzhou),
      );
    }
    if (query.view == FeatureQueryView.cgyyOrderDetail &&
        query.orderId != null) {
      return (null, CgyyOrderDetailKey(query.orderId!));
    }
    return (
      null,
      CgyyOrdersKey(
        page: query.page,
        size: query.size <= 0 ? 20 : query.size,
        hangzhou: hangzhou,
      ),
    );
  }

  (CoreSlotId?, DynamicResourceKey?) _resolveLibbookTarget(
    FeatureQuery query,
    String today,
  ) {
    if (query.view == FeatureQueryView.libbookAreas &&
        query.premisesId != null) {
      return (
        null,
        LibbookAreasKey(
          premisesId: query.premisesId!,
          storeyId: query.storeyId,
          day: today,
        ),
      );
    }
    if (query.view == FeatureQueryView.libbookAreaDetail &&
        query.areaId != null) {
      return (null, LibbookAreaDetailKey(query.areaId!));
    }
    if (query.view == FeatureQueryView.libbookSeats &&
        query.areaId != null &&
        query.startTime != null &&
        query.endTime != null) {
      return (
        null,
        LibbookSeatsKey(
          areaId: query.areaId!,
          day: today,
          segment: query.segment ?? '',
          startTime: query.startTime!,
          endTime: query.endTime!,
        ),
      );
    }
    if (query.view == FeatureQueryView.libbookBookings) {
      return (
        null,
        LibbookBookingsKey(
          page: query.page <= 0 ? 1 : query.page,
          limit: query.size <= 0 ? 20 : query.size,
        ),
      );
    }
    return (null, LibbookLibrariesKey(today));
  }

  (CoreSlotId?, DynamicResourceKey?) _resolveYgdkTarget(FeatureQuery query) {
    if (query.view == FeatureQueryView.ygdkRecords ||
        query.view == FeatureQueryView.summary) {
      return (
        null,
        YgdkRecordsKey(
          classifyId: query.siteId,
          page: query.page <= 0 ? 1 : query.page,
          size: query.size <= 0 ? 20 : query.size,
        ),
      );
    }
    return (CoreSlotId.ygdk, null);
  }
}
