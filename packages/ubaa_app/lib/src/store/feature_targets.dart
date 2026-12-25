import 'package:ubaa_app/domain.dart';

import 'course_hub_store.dart';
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

  FeatureTarget resolve(FeatureId feature, FeatureQuery query) {
    // 显式日历选日直接使用选中的年月日，避免 UTC+9..+14 换算至东八区时出现 -1 天偏移。
    late final today = query.date != null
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
      FeatureId.classroom => ClassroomsKey(
        campus: query.campus ?? 1,
        date: today,
      ),
      FeatureId.spoc =>
        query.assignmentId != null
            ? SpocDetailKey(query.assignmentId!)
            : CoreSlotId.spocAssignments,
      FeatureId.judge =>
        query.courseId != null && query.assignmentId != null
            ? JudgeDetailKey(
                courseId: query.courseId!,
                assignmentId: query.assignmentId!,
              )
            : (query.includeExpired
                  ? const JudgeSummariesKey(includeExpired: true)
                  : CoreSlotId.judgeSummaries),
      FeatureId.ygdk => _resolveYgdkTarget(query),
      FeatureId.evaluation => CoreSlotId.evaluation,
      FeatureId.signin => CoreSlotId.signinToday,
    };
  }

  FeatureTarget _resolveScheduleTarget(FeatureQuery query) {
    if (query.view == FeatureQueryView.scheduleTerms) {
      return CoreSlotId.scheduleTerms;
    }
    if (query.view == FeatureQueryView.scheduleWeeks) {
      final term = query.term?.trim();
      if (term != null && term.isNotEmpty) {
        final active = _store.activeTermCode;
        final shared = _store.scheduleWeeks.value;
        if (active == term && (shared.hasData || shared.isBusy)) {
          return CoreSlotId.scheduleWeeks;
        }
        return ScheduleWeeksKey(term);
      }
      return CoreSlotId.scheduleWeeks;
    }
    if (query.view == FeatureQueryView.scheduleWeek &&
        query.term != null &&
        query.week != null) {
      if (_isSharedCurrentScheduleWeek(query.term!, query.week!)) {
        return CoreSlotId.scheduleWeek;
      }
      return ScheduleWeekKey(term: query.term!, week: query.week!);
    }
    return CoreSlotId.scheduleToday;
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

  FeatureTarget _resolveExamTarget(FeatureQuery query) {
    if (query.view == FeatureQueryView.examTerms) {
      return CoreSlotId.examTerms;
    }
    if (query.term != null) {
      return ExamArrangementKey(query.term!);
    }
    return CoreSlotId.exams;
  }

  FeatureTarget _resolveGradesTarget(FeatureQuery query) {
    if (query.view == FeatureQueryView.gradesTerms) {
      return CoreSlotId.scheduleTerms;
    }
    if (query.view == FeatureQueryView.gradesOverview) {
      return const GradesOverviewKey();
    }
    if (query.term != null) {
      return GradesTermKey(query.term!);
    }
    return CoreSlotId.grades;
  }

  FeatureTarget _resolveBykcTarget(FeatureQuery query) {
    if (query.view == FeatureQueryView.bykcStatistics) {
      return const BykcStatisticsKey();
    }
    if (query.view == FeatureQueryView.bykcProfile) {
      return const BykcProfileKey();
    }
    if (query.view == FeatureQueryView.bykcChosenCourses) {
      if (query.courseId != null) {
        return BykcChosenDetailKey(int.tryParse(query.courseId!) ?? 0);
      }
      return CoreSlotId.bykcChosen;
    }
    if (query.courseId != null) {
      return BykcCourseDetailKey(
        courseId: int.tryParse(query.courseId!) ?? 0,
        full: query.view == FeatureQueryView.bykcDetail,
      );
    }
    return BykcCoursesKey(
      page: query.page <= 0 ? 1 : query.page,
      size: query.size <= 0 ? 8 : query.size,
      all: true,
    );
  }

  CgyyKey _resolveCgyyTarget(
    FeatureId feature,
    FeatureQuery query,
    String today,
  ) {
    final hangzhou = feature == FeatureId.hangzhouCgyy;
    if (query.view == FeatureQueryView.summary) {
      return CgyySitesKey(hangzhou: hangzhou);
    }
    if (query.view == FeatureQueryView.cgyyDayInfo) {
      return CgyyDayKey(
        siteId: query.siteId ?? 0,
        date: today,
        hangzhou: hangzhou,
      );
    }
    if (query.view == FeatureQueryView.cgyyOrderDetail &&
        query.orderId != null) {
      return CgyyOrderDetailKey(query.orderId!);
    }
    return CgyyOrdersKey(
      page: query.page,
      size: query.size <= 0 ? 20 : query.size,
      hangzhou: hangzhou,
    );
  }

  LibbookKey _resolveLibbookTarget(FeatureQuery query, String today) {
    if (query.view == FeatureQueryView.libbookAreas &&
        query.premisesId != null) {
      return LibbookAreasKey(
        premisesId: query.premisesId!,
        storeyId: query.storeyId,
        day: today,
      );
    }
    if (query.view == FeatureQueryView.libbookAreaDetail &&
        query.areaId != null) {
      return LibbookAreaDetailKey(query.areaId!);
    }
    if (query.view == FeatureQueryView.libbookSeats &&
        query.areaId != null &&
        query.startTime != null &&
        query.endTime != null) {
      return LibbookSeatsKey(
        areaId: query.areaId!,
        day: today,
        segment: query.segment ?? '',
        startTime: query.startTime!,
        endTime: query.endTime!,
      );
    }
    if (query.view == FeatureQueryView.libbookBookings) {
      return LibbookBookingsKey(
        page: query.page <= 0 ? 1 : query.page,
        limit: query.size <= 0 ? 20 : query.size,
      );
    }
    return LibbookLibrariesKey(today);
  }

  FeatureTarget _resolveYgdkTarget(FeatureQuery query) {
    if (query.view == FeatureQueryView.ygdkRecords ||
        query.view == FeatureQueryView.summary) {
      return YgdkRecordsKey(
        classifyId: query.siteId,
        page: query.page <= 0 ? 1 : query.page,
        size: query.size <= 0 ? 20 : query.size,
      );
    }
    return CoreSlotId.ygdk;
  }
}
