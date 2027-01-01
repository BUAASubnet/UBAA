import 'dart:async';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

FakeBridgeAdapter featureAdapter({
  FutureOr<ReadResult<BridgeTodaySchedule>> Function()? readScheduleToday,
  FutureOr<ReadResult<List<Term>>> Function()? readScheduleTerms,
  FutureOr<ReadResult<List<Week>>> Function(String term)? readScheduleWeeks,
  FutureOr<ReadResult<WeeklySchedule>> Function(String term, int week)?
  readScheduleWeek,
  Future<Object> Function(LibbookKey)? readLibrary,
  Future<ReadResult<EvaluationCoursesResponse>> Function()? readEvaluation,
  Future<ReadResult<BridgeClassroomQuery>> Function(ClassroomsKey)?
  readClassrooms,
  FutureOr<ReadResult<YgdkOverview>> Function()? readYgdkOverview,
  FutureOr<ReadResult<YgdkRecordsPage>> Function(YgdkRecordsKey)?
  readYgdkRecords,
  FutureOr<ReadResult<List<SigninClass>>> Function()? readSigninToday,
  FutureOr<ReadResult<SigninAttendanceCourses>> Function(String? termCode)?
  readSigninAttendanceCourses,
  FutureOr<ReadResult<SigninCourseAttendance>> Function(String courseId)?
  readSigninCourseAttendance,
  FutureOr<Object> Function(CgyyKey)? readCgyy,
  FutureOr<ReadResult<List<BykcChosenCourse>>> Function()? readBykcChosen,
  FutureOr<Object> Function(BykcKey)? readBykc,
  FutureOr<ReadResult<ExamArrangement>> Function(String? term)? readExams,
  FutureOr<ReadResult<List<Term>>> Function()? readExamTerms,
  FutureOr<ReadResult<GradeData>> Function(String? term)? readGrades,
  FutureOr<ReadResult<GradeOverview>> Function()? readGradesOverview,
  FutureOr<ReadResult<SpocAssignments>> Function()? readSpocAssignments,
  FutureOr<ReadResult<SpocAssignmentDetail>> Function(String assignmentId)?
  readSpocDetail,
  FutureOr<ReadResult<List<JudgeAssignmentSummary>>> Function(
    bool includeExpired,
  )?
  readJudgeSummaries,
  FutureOr<ReadResult<JudgeAssignmentDetail>> Function(
    String courseId,
    String assignmentId,
  )?
  readJudgeDetail,
  Future<List<HomeTodo>> Function()? homeTodos,
  void Function(FakeBridgeSessionClient)? configure,
  int mutationSeq = 1,
}) {
  BootstrapData bootstrap(String identity) => sampleBootstrapData(
    accountId: identity,
    todayClasses: const <TodayClass>[],
    mutationSeq: mutationSeq,
  );
  Future<ReadResult<List<Week>>> scheduleWeeks(
    FakeBridgeSessionClient client,
  ) async {
    if (readScheduleTerms == null || readScheduleWeeks == null) {
      return client.defaultCoreValue(CoreSlotId.scheduleWeeks)!
          as ReadResult<List<Week>>;
    }
    final terms = await readScheduleTerms();
    final term = terms.data.where((t) => t.selected).singleOrNull;
    if (term == null) {
      return const ReadResult<List<Week>>(
        data: <Week>[],
        resolvedRoute: ConnectionMode.direct,
      );
    }
    return readScheduleWeeks(term.itemCode);
  }

  Future<ReadResult<WeeklySchedule>> scheduleWeek(
    FakeBridgeSessionClient client,
  ) async {
    if (readScheduleTerms == null ||
        readScheduleWeeks == null ||
        readScheduleWeek == null) {
      return client.defaultCoreValue(CoreSlotId.scheduleWeek)!
          as ReadResult<WeeklySchedule>;
    }
    final terms = await readScheduleTerms();
    final term = terms.data.where((t) => t.selected).singleOrNull;
    if (term == null) {
      return const ReadResult<WeeklySchedule>(
        data: WeeklySchedule(
          arrangedList: <CourseClass>[],
          code: '',
          name: '',
          sectionTimes: <SectionTime>[],
        ),
        resolvedRoute: ConnectionMode.direct,
      );
    }
    final weeks = await readScheduleWeeks(term.itemCode);
    final week = weeks.data.where((w) => w.curWeek).singleOrNull;
    if (week == null) {
      return const ReadResult<WeeklySchedule>(
        data: WeeklySchedule(
          arrangedList: <CourseClass>[],
          code: '',
          name: '',
          sectionTimes: <SectionTime>[],
        ),
        resolvedRoute: ConnectionMode.direct,
      );
    }
    return readScheduleWeek(term.itemCode, week.serialNumber);
  }

  FakeBridgeSessionClient build(String identity) {
    final client = FakeBridgeSessionClient(accountId: identity);
    client.onProjectHomeTodos = (_) async =>
        homeTodos?.call() ?? const <HomeTodo>[];
    client.onFetchCoreSlot = (id, _, _) async => switch (id) {
      CoreSlotId.scheduleToday =>
        readScheduleToday?.call() ?? client.defaultCoreValue(id),
      CoreSlotId.scheduleTerms =>
        readScheduleTerms?.call() ?? client.defaultCoreValue(id),
      CoreSlotId.scheduleWeeks => await scheduleWeeks(client),
      CoreSlotId.scheduleWeek => await scheduleWeek(client),
      CoreSlotId.exams => readExams?.call(null) ?? client.defaultCoreValue(id),
      CoreSlotId.examTerms =>
        readExamTerms?.call() ?? client.defaultCoreValue(id),
      CoreSlotId.grades =>
        readGrades?.call(null) ?? client.defaultCoreValue(id),
      CoreSlotId.bykcChosen =>
        readBykcChosen?.call() ?? client.defaultCoreValue(id),
      CoreSlotId.cgyyOrders =>
        readCgyy?.call(const CgyyOrdersKey()) ?? client.defaultCoreValue(id),
      CoreSlotId.spocAssignments =>
        readSpocAssignments?.call() ?? client.defaultCoreValue(id),
      CoreSlotId.judgeSummaries =>
        readJudgeSummaries?.call(false) ?? client.defaultCoreValue(id),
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
      ScheduleWeeksKey(:final term) =>
        readScheduleWeeks?.call(term) ?? client.defaultDynamicValue(key),
      ScheduleWeekKey(:final term, :final week) =>
        readScheduleWeek?.call(term, week) ?? client.defaultDynamicValue(key),
      ExamArrangementKey(:final term) =>
        readExams?.call(term) ?? client.defaultDynamicValue(key),
      GradesTermKey(:final term) =>
        readGrades?.call(term) ?? client.defaultDynamicValue(key),
      BykcKey() => readBykc?.call(key) ?? client.defaultDynamicValue(key),
      ClassroomsKey() =>
        readClassrooms?.call(key) ?? client.defaultDynamicValue(key),
      ClassroomDetailKey() => client.defaultDynamicValue(key),
      SpocDetailKey(:final assignmentId) =>
        readSpocDetail?.call(assignmentId) ?? client.defaultDynamicValue(key),
      JudgeDetailKey(:final courseId, :final assignmentId) =>
        readJudgeDetail?.call(courseId, assignmentId) ??
            client.defaultDynamicValue(key),
      YgdkRecordsKey() =>
        readYgdkRecords?.call(key) ?? client.defaultDynamicValue(key),
      CgyyKey() => readCgyy?.call(key) ?? client.defaultDynamicValue(key),
      LibbookKey() => readLibrary?.call(key) ?? client.defaultDynamicValue(key),
      LibraryLoansKey() => client.defaultDynamicValue(key),
      JudgeSummariesKey(:final includeExpired) =>
        readJudgeSummaries?.call(includeExpired) ??
            client.defaultDynamicValue(key),
      GradesOverviewKey() =>
        readGradesOverview?.call() ?? client.defaultDynamicValue(key),
      SigninAttendanceCoursesKey(:final termCode) =>
        readSigninAttendanceCourses?.call(termCode) ??
            client.defaultDynamicValue(key),
      SigninCourseAttendanceKey(:final courseId) =>
        readSigninCourseAttendance?.call(courseId) ??
            client.defaultDynamicValue(key),
      RepairListKey() ||
      DormitoryKey() ||
      HealthCloudKey() ||
      IhomeConfigKey() => client.defaultDynamicValue(key),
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
