import 'dart:async';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

FakeBridgeAdapter featureAdapter({
  required FutureOr<FeatureResult> Function(FeatureId, FeatureQuery) read,
  Future<FeatureResult> Function(LibbookKey)? readLibrary,
  Future<List<HomeTodo>> Function()? homeTodos,
  void Function(FakeBridgeSessionClient)? configure,
  int mutationSeq = 1,
}) {
  BootstrapData bootstrap(String identity) => sampleBootstrapData(
    accountId: identity,
    todayDetails: const [],
    weekSchedule: const FeatureResult.empty(),
    mutationSeq: mutationSeq,
  );
  Future<FeatureResult> schedule(bool courses) async {
    final terms = await read(
      FeatureId.schedule,
      const FeatureQuery(view: FeatureQueryView.scheduleTerms),
    );
    final term = terms.details
        .map((item) => item.presentation)
        .whereType<TermPresentation>()
        .where((term) => term.selected)
        .singleOrNull;
    if (term == null) return const FeatureResult.empty();
    final weeks = await read(
      FeatureId.schedule,
      FeatureQuery(view: FeatureQueryView.scheduleWeeks, term: term.code),
    );
    if (!courses) return weeks;
    final week = weeks.details
        .map((item) => item.presentation)
        .whereType<WeekPresentation>()
        .where((week) => week.current)
        .singleOrNull;
    if (week == null) return const FeatureResult.empty();
    return read(
      FeatureId.schedule,
      FeatureQuery(
        view: FeatureQueryView.scheduleWeek,
        term: term.code,
        week: week.number,
      ),
    );
  }

  FakeBridgeSessionClient build(String identity) {
    final client = FakeBridgeSessionClient(accountId: identity)
      ..localCoreFallsThroughToFetch = true;
    client.onProjectHomeTodos = (_) async =>
        homeTodos?.call() ?? const <HomeTodo>[];
    client.onFetchCoreSlot = (id, _, _) async => switch (id) {
      CoreSlotId.scheduleToday => read(
        FeatureId.schedule,
        const FeatureQuery(),
      ),
      CoreSlotId.scheduleTerms => read(
        FeatureId.schedule,
        const FeatureQuery(view: FeatureQueryView.scheduleTerms),
      ),
      CoreSlotId.scheduleWeeks => schedule(false),
      CoreSlotId.scheduleWeek => schedule(true),
      CoreSlotId.exams => read(FeatureId.exam, const FeatureQuery()),
      CoreSlotId.examTerms => read(
        FeatureId.exam,
        const FeatureQuery(view: FeatureQueryView.examTerms),
      ),
      CoreSlotId.grades => read(FeatureId.grades, const FeatureQuery()),
      CoreSlotId.bykcChosen => read(
        FeatureId.bykc,
        const FeatureQuery(view: FeatureQueryView.bykcChosenCourses),
      ),
      CoreSlotId.cgyyOrders => read(
        FeatureId.cgyy,
        const FeatureQuery(view: FeatureQueryView.cgyyOrders),
      ),
      CoreSlotId.spocAssignments => read(FeatureId.spoc, const FeatureQuery()),
      CoreSlotId.judgeSummaries => read(FeatureId.judge, const FeatureQuery()),
      CoreSlotId.ygdk => read(FeatureId.ygdk, const FeatureQuery()),
      CoreSlotId.evaluation => read(FeatureId.evaluation, const FeatureQuery()),
      CoreSlotId.signinToday => read(FeatureId.signin, const FeatureQuery()),
      CoreSlotId.homeTodos => homeTodos?.call() ?? const <HomeTodo>[],
      CoreSlotId.courseHub => const CourseHubSnapshot(sources: {}),
      _ => client.defaultCoreValue(id),
    };
    client.onFetchDynamicSlot = (key, _, _) async => switch (key) {
      ScheduleWeeksKey(:final term) => read(
        FeatureId.schedule,
        FeatureQuery(view: FeatureQueryView.scheduleWeeks, term: term),
      ),
      ScheduleWeekKey(:final term, :final week) => read(
        FeatureId.schedule,
        FeatureQuery(
          view: FeatureQueryView.scheduleWeek,
          term: term,
          week: week,
        ),
      ),
      ExamArrangementKey(:final term) => read(
        FeatureId.exam,
        FeatureQuery(term: term),
      ),
      GradesTermKey(:final term) => read(
        FeatureId.grades,
        FeatureQuery(term: term),
      ),
      BykcCoursesKey(:final page, :final size) => read(
        FeatureId.bykc,
        FeatureQuery(view: FeatureQueryView.summary, page: page, size: size),
      ),
      BykcCourseDetailKey(:final courseId, :final full) => read(
        FeatureId.bykc,
        FeatureQuery(
          view: full
              ? FeatureQueryView.bykcDetail
              : FeatureQueryView.bykcChosenCourses,
          courseId: '$courseId',
        ),
      ),
      ClassroomsKey(:final campus, :final date) => read(
        FeatureId.classroom,
        FeatureQuery(campus: campus, date: DateTime.tryParse(date)),
      ),
      SpocDetailKey(:final assignmentId) => read(
        FeatureId.spoc,
        FeatureQuery(
          view: FeatureQueryView.spocDetail,
          assignmentId: assignmentId,
        ),
      ),
      JudgeDetailKey(:final courseId, :final assignmentId) => read(
        FeatureId.judge,
        FeatureQuery(
          view: FeatureQueryView.judgeDetail,
          courseId: courseId,
          assignmentId: assignmentId,
        ),
      ),
      YgdkRecordsKey(:final classifyId, :final page, :final size) => read(
        FeatureId.ygdk,
        FeatureQuery(
          view: FeatureQueryView.ygdkRecords,
          siteId: classifyId,
          page: page,
          size: size,
        ),
      ),
      CgyyDayKey(:final siteId, :final date, :final hangzhou) => read(
        hangzhou ? FeatureId.hangzhouCgyy : FeatureId.cgyy,
        FeatureQuery(
          view: siteId == 0
              ? FeatureQueryView.summary
              : FeatureQueryView.cgyyDayInfo,
          siteId: siteId == 0 ? null : siteId,
          date: DateTime.tryParse(date),
        ),
      ),
      CgyyOrderDetailKey(:final orderId) => read(
        FeatureId.cgyy,
        FeatureQuery(view: FeatureQueryView.cgyyOrderDetail, orderId: orderId),
      ),
      CgyyOrdersKey(:final page, :final size, :final hangzhou) => read(
        hangzhou ? FeatureId.hangzhouCgyy : FeatureId.cgyy,
        FeatureQuery(view: FeatureQueryView.cgyyOrders, page: page, size: size),
      ),
      LibbookKey() =>
        readLibrary?.call(key) ?? read(FeatureId.libbook, _libraryQuery(key)),
      LibraryLoansKey() => const <LibraryLoan>[],
      CgyySitesKey(:final hangzhou) => read(
        hangzhou ? FeatureId.hangzhouCgyy : FeatureId.cgyy,
        const FeatureQuery(view: FeatureQueryView.summary),
      ),
      BykcStatisticsKey() => read(
        FeatureId.bykc,
        const FeatureQuery(view: FeatureQueryView.bykcStatistics),
      ),
      BykcProfileKey() => read(
        FeatureId.bykc,
        const FeatureQuery(view: FeatureQueryView.bykcProfile),
      ),
      BykcChosenDetailKey(:final courseId) => read(
        FeatureId.bykc,
        FeatureQuery(
          view: FeatureQueryView.bykcChosenCourses,
          courseId: '$courseId',
        ),
      ),
      JudgeSummariesKey(:final includeExpired) => read(
        FeatureId.judge,
        FeatureQuery(includeExpired: includeExpired),
      ),
      GradesOverviewKey() => read(
        FeatureId.grades,
        const FeatureQuery(view: FeatureQueryView.gradesOverview),
      ),
    };
    configure?.call(client);
    return client;
  }

  return FakeBridgeAdapter(
    openClientFactory: () => build('fixture-user'),
    accountClientFactory: (_, identity) => build(identity)..savedSession = true,
    bootstrapFactory: (_, identity) => bootstrap(identity),
  );
}

FeatureQuery _libraryQuery(LibbookKey key) => switch (key) {
  LibbookLibrariesKey() => FeatureQuery(date: DateTime.tryParse(key.day)),
  LibbookAreasKey() => FeatureQuery(
    view: FeatureQueryView.libbookAreas,
    premisesId: key.premisesId,
    storeyId: key.storeyId,
    date: DateTime.tryParse(key.day),
  ),
  LibbookAreaDetailKey() => FeatureQuery(
    view: FeatureQueryView.libbookAreaDetail,
    areaId: key.areaId,
  ),
  LibbookBookingsKey() => FeatureQuery(
    view: FeatureQueryView.libbookBookings,
    page: key.page,
    size: key.limit,
  ),
  LibbookSeatsKey() => FeatureQuery(
    view: FeatureQueryView.libbookSeats,
    areaId: key.areaId,
    date: DateTime.tryParse(key.day),
    segment: key.segment,
    startTime: key.startTime,
    endTime: key.endTime,
  ),
};
