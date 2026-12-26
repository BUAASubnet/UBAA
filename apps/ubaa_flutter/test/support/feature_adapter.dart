import 'dart:async';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

FakeBridgeAdapter featureAdapter({
  required FutureOr<FeatureResult> Function(FeatureId, FeatureQuery) read,
  Future<Object> Function(LibbookKey)? readLibrary,
  Future<ReadResult<EvaluationCoursesResponse>> Function()? readEvaluation,
  Future<ReadResult<BridgeClassroomQuery>> Function(ClassroomsKey)?
  readClassrooms,
  FutureOr<ReadResult<YgdkOverview>> Function()? readYgdkOverview,
  FutureOr<ReadResult<YgdkRecordsPage>> Function(YgdkRecordsKey)?
  readYgdkRecords,
  FutureOr<ReadResult<List<SigninClass>>> Function()? readSigninToday,
  FutureOr<Object> Function(CgyyKey)? readCgyy,
  FutureOr<ReadResult<List<BykcChosenCourse>>> Function()? readBykcChosen,
  FutureOr<Object> Function(BykcKey)? readBykc,
  FutureOr<ReadResult<ExamArrangement>> Function(String? term)? readExams,
  FutureOr<ReadResult<List<Term>>> Function()? readExamTerms,
  FutureOr<ReadResult<GradeData>> Function(String? term)? readGrades,
  FutureOr<ReadResult<GradeOverview>> Function()? readGradesOverview,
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
      CoreSlotId.exams => readExams?.call(null) ?? client.defaultCoreValue(id),
      CoreSlotId.examTerms =>
        readExamTerms?.call() ?? client.defaultCoreValue(id),
      CoreSlotId.grades =>
        readGrades?.call(null) ?? client.defaultCoreValue(id),
      CoreSlotId.bykcChosen =>
        readBykcChosen?.call() ?? client.defaultCoreValue(id),
      CoreSlotId.cgyyOrders =>
        readCgyy?.call(const CgyyOrdersKey()) ?? client.defaultCoreValue(id),
      CoreSlotId.spocAssignments => read(FeatureId.spoc, const FeatureQuery()),
      CoreSlotId.judgeSummaries => read(FeatureId.judge, const FeatureQuery()),
      CoreSlotId.ygdk =>
        readYgdkOverview?.call() ?? client.defaultCoreValue(id),
      CoreSlotId.evaluation =>
        readEvaluation?.call() ?? client.defaultCoreValue(id),
      CoreSlotId.signinToday =>
        readSigninToday?.call() ?? client.defaultCoreValue(id),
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
      ExamArrangementKey(:final term) =>
        readExams?.call(term) ?? client.defaultDynamicValue(key),
      GradesTermKey(:final term) =>
        readGrades?.call(term) ?? client.defaultDynamicValue(key),
      BykcKey() => readBykc?.call(key) ?? client.defaultDynamicValue(key),
      ClassroomsKey() =>
        readClassrooms?.call(key) ?? client.defaultDynamicValue(key),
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
      YgdkRecordsKey() =>
        readYgdkRecords?.call(key) ?? client.defaultDynamicValue(key),
      CgyyKey() => readCgyy?.call(key) ?? client.defaultDynamicValue(key),
      LibbookKey() => readLibrary?.call(key) ?? client.defaultDynamicValue(key),
      LibraryLoansKey() => client.defaultDynamicValue(key),
      JudgeSummariesKey(:final includeExpired) => read(
        FeatureId.judge,
        FeatureQuery(includeExpired: includeExpired),
      ),
      GradesOverviewKey() =>
        readGradesOverview?.call() ?? client.defaultDynamicValue(key),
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
