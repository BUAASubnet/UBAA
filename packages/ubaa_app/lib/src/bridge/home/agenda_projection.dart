import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';

import '../agenda/school.dart';

Future<HomeTodoProjection> projectLiveHomeTodos(
  HomeTodoRequest request, {
  BridgeAgendaStore? agendaStore,
}) async {
  if (agendaStore == null) {
    return bridgeHomeTodoProjection(
      const [],
      request,
      overlayFailure: AgendaFailure.inactive,
    );
  }
  try {
    final rows = await agendaStore.projectHome(
      values: bridgeHomeAgendaInputs(request),
      context: bridgeHomeAgendaContext(request),
    );
    return bridgeHomeTodoProjection(rows, request);
  } on BridgeAgendaError catch (error) {
    return bridgeHomeTodoProjection(
      const [],
      request,
      overlayFailure: bridgeAgendaFailure(error.failure),
    );
  } on PanicException {
    return bridgeHomeTodoProjection(
      const [],
      request,
      overlayFailure: AgendaFailure.unavailable,
    );
  }
}

AgendaFailure bridgeAgendaFailure(CacheError f) => switch (f) {
  CacheError.unavailable => AgendaFailure.unavailable,
  CacheError.invalidInput => AgendaFailure.invalidInput,
  CacheError.corrupt => AgendaFailure.corrupt,
  CacheError.unsupportedVersion => AgendaFailure.unsupportedVersion,
  CacheError.inactive => AgendaFailure.inactive,
  CacheError.superseded => AgendaFailure.superseded,
  CacheError.capacity => AgendaFailure.capacity,
  CacheError.busy => AgendaFailure.busy,
};

BridgeHomeAgendaInput bridgeHomeAgendaInputs(HomeTodoRequest request) {
  final collector = _AgendaCollector(homeDateKey(homeCampusTime(request.now)));
  for (final snapshot in request.snapshots.values) {
    if (!homeAgendaSource(snapshot)) continue;
    final query = snapshot.readContext?.query;
    for (final detail in snapshot.details) {
      collector.collectDetail(snapshot, detail, query);
    }
  }
  if (request.ygdk case final ygdkSlot?) {
    final result = ygdkSlot.data;
    if (result != null &&
        (!ygdkSlot.isBusy ||
            ygdkSlot.updatedAt != null ||
            result.evidence != null) &&
        (result.evidence?.complete != false ||
            result.evidence?.origin == DataOrigin.mixed)) {
      collector.ygdk.add(
        BridgeHomeYgdk(
          weekCount: result.data.summary.weekCount,
          termCount: result.data.summary.observedTermCount ?? 0,
        ),
      );
    }
  }
  if (request.signinToday case final signinSlot?) {
    final result = signinSlot.data;
    if (result != null &&
        (!signinSlot.isBusy ||
            signinSlot.updatedAt != null ||
            result.evidence != null)) {
      final fresh =
          !signinSlot.stale &&
          !signinSlot.isBusy &&
          signinSlot.issue == null &&
          result.partialError == null &&
          result.evidence?.origin != DataOrigin.persisted &&
          result.evidence?.complete != false;
      final updatedAt = signinSlot.updatedAt ?? result.evidence?.fetchedAt;
      final date =
          result.evidence?.scopeDate ??
          (updatedAt == null
              ? collector.date
              : homeDateKey(homeCampusTime(updatedAt)));
      for (final course in result.data) {
        collector.signin.add(
          BridgeHomeSignin(
            fresh: fresh,
            date: date,
            courseId: course.courseId,
            title: course.courseName,
            start: course.classBeginTime,
            end: course.classEndTime,
            signStatus: course.signStatus,
          ),
        );
      }
    }
  }
  if (request.cgyyOrders case final cgyySlot?) {
    final result = cgyySlot.data;
    if (result != null &&
        (!cgyySlot.isBusy ||
            cgyySlot.updatedAt != null ||
            result.evidence != null)) {
      for (final order in result.data.content) {
        collector.cgyy.add(_homeCgyy(order));
      }
    }
  }
  if (request.bykcChosen case final bykcSlot?) {
    final result = bykcSlot.data;
    if (result != null &&
        (!bykcSlot.isBusy ||
            bykcSlot.updatedAt != null ||
            result.evidence != null)) {
      for (final course in result.data) {
        collector.bykc.add(_homeBykc(course));
      }
    }
  }
  if (request.exams case final examsSlot?) {
    final result = examsSlot.data;
    if (result != null &&
        (!examsSlot.isBusy ||
            examsSlot.updatedAt != null ||
            result.evidence != null)) {
      final term =
          result.evidence?.scopeTerm ?? request.currentWeek?.responseTerm ?? '';
      for (final exam in result.data.arranged) {
        collector.exam.add(_homeExam(exam, term));
      }
    }
  }
  return collector.build();
}

final class _AgendaCollector {
  _AgendaCollector(this.date);

  final String date;
  final List<BridgeHomeBykc> bykc = <BridgeHomeBykc>[];
  final List<BridgeHomeSpoc> spoc = <BridgeHomeSpoc>[];
  final List<BridgeHomeJudge> judge = <BridgeHomeJudge>[];
  final List<BridgeHomeCgyy> cgyy = <BridgeHomeCgyy>[];
  final List<BridgeHomeSignin> signin = <BridgeHomeSignin>[];
  final List<BridgeHomeExam> exam = <BridgeHomeExam>[];
  final List<BridgeHomeYgdk> ygdk = <BridgeHomeYgdk>[];

  BridgeHomeAgendaInput build() => BridgeHomeAgendaInput(
    bykc: bykc,
    spoc: spoc,
    judge: judge,
    cgyy: cgyy,
    signin: signin,
    exam: exam,
    ygdk: ygdk,
  );

  void collectDetail(
    FeatureSnapshot snapshot,
    FeatureDetail detail,
    FeatureQuery? query,
  ) {
    final p = detail.presentation;
    switch ((snapshot.feature, p)) {
      case (FeatureId.spoc, SpocAssignmentPresentation p) when !p.isDetail:
        spoc.add(
          BridgeHomeSpoc(
            assignmentId: p.assignmentId,
            title: detail.title,
            courseName: p.courseName,
            start: p.startTime,
            due: p.dueTime,
            status: _submission(p.status),
            statusText: p.statusText,
          ),
        );
      case (FeatureId.judge, JudgeAssignmentPresentation p) when !p.isDetail:
        judge.add(
          BridgeHomeJudge(
            courseId: p.courseId,
            assignmentId: p.assignmentId,
            title: detail.title,
            courseName: p.courseName,
            due: p.dueTime,
            status: _submission(p.status),
            statusText: p.statusText,
          ),
        );
      case (
        FeatureId.schedule ||
            FeatureId.exam ||
            FeatureId.grades ||
            FeatureId.bykc ||
            FeatureId.classroom ||
            FeatureId.spoc ||
            FeatureId.judge ||
            FeatureId.libbook ||
            FeatureId.signin ||
            FeatureId.cgyy ||
            FeatureId.hangzhouCgyy ||
            FeatureId.ygdk ||
            FeatureId.evaluation,
        _,
      ):
        break;
    }
  }
}

BridgeHomeBykc _homeBykc(BykcChosenCourse p) => BridgeHomeBykc(
  courseId: p.courseId,
  title: p.courseName,
  teacher: p.courseTeacher,
  place: p.coursePosition,
  start: p.courseStartDate,
  end: p.courseEndDate,
  checkin: p.checkin,
  pass: p.pass,
);

BridgeHomeCgyy _homeCgyy(CgyyOrder p) => BridgeHomeCgyy(
  orderId: p.id,
  venue: p.venueName,
  space: p.venueSpaceName,
  site: p.siteName,
  theme: p.theme,
  purpose: p.purposeTypeName,
  start: p.reservationStartDate,
  end: p.reservationEndDate,
  orderStatus: p.orderStatus,
  checkStatus: p.checkStatus,
);

BridgeHomeExam _homeExam(Exam p, String term) => BridgeHomeExam(
  term: term,
  title: p.courseName,
  taskId: p.taskId,
  courseNo: p.courseNo,
  date: p.examDate,
  start: p.startTime,
  end: p.endTime,
  place: p.examPlace,
  seat: p.examSeatNo,
  status: p.examStatus,
);

bool homeAgendaSource(FeatureSnapshot snapshot) {
  if (snapshot.status != FeatureLoadStatus.success &&
      snapshot.status != FeatureLoadStatus.stale &&
      snapshot.status != FeatureLoadStatus.empty &&
      !(snapshot.status == FeatureLoadStatus.loading &&
          snapshot.updatedAt != null)) {
    return false;
  }
  final query = snapshot.readContext?.query;
  return switch (snapshot.feature) {
    FeatureId.spoc ||
    FeatureId.judge => query == null || query.view == FeatureQueryView.summary,
    FeatureId.schedule ||
    FeatureId.exam ||
    FeatureId.grades ||
    FeatureId.bykc ||
    FeatureId.classroom ||
    FeatureId.libbook ||
    FeatureId.signin ||
    FeatureId.ygdk ||
    FeatureId.cgyy ||
    FeatureId.hangzhouCgyy ||
    FeatureId.evaluation => false,
  };
}

BridgeAgendaSubmission _submission(AssignmentSubmissionStatus s) => switch (s) {
  AssignmentSubmissionStatus.submitted => BridgeAgendaSubmission.submitted,
  AssignmentSubmissionStatus.partial => BridgeAgendaSubmission.partial,
  AssignmentSubmissionStatus.unsubmitted => BridgeAgendaSubmission.unsubmitted,
  AssignmentSubmissionStatus.unknown => BridgeAgendaSubmission.unknown,
};

BridgeHomeAgendaContext bridgeHomeAgendaContext(HomeTodoRequest r) {
  final sunlightRoute = r.ygdk?.data?.resolvedRoute;
  final w =
      r.currentWeekRoute != null &&
          sunlightRoute != null &&
          r.currentWeekRoute != sunlightRoute
      ? null
      : r.currentWeek;
  final campus = homeCampusTime(r.now);
  final hh = campus.hour.toString().padLeft(2, '0');
  final mm = campus.minute.toString().padLeft(2, '0');
  final ss = campus.second.toString().padLeft(2, '0');
  return BridgeHomeAgendaContext(
    now: BridgeAgendaTime(
      rfc3339: '${homeDateKey(campus)}T$hh:$mm:$ss+08:00',
      timezone: 'Asia/Shanghai',
    ),
    currentWeek: w == null
        ? null
        : Week(
            startDate: w.startDate,
            endDate: w.endDate,
            term: w.responseTerm,
            curWeek: w.current,
            serialNumber: w.number,
            name: '',
          ),
    ygdkEnabled: r.reminder.enabled,
    ygdkWeekDone:
        w != null && r.reminder.weekDoneKey == '${w.responseTerm}:${w.number}',
    ygdkTermDone: w != null && r.reminder.termDoneKey == w.responseTerm,
  );
}

HomeTodoProjection bridgeHomeTodoProjection(
  List<BridgeAgendaEntry> rows,
  HomeTodoRequest request, {
  AgendaFailure? overlayFailure,
}) {
  if (overlayFailure != null) {
    return HomeTodoProjection(const [], overlayFailure: overlayFailure);
  }
  final now = homeCampusTime(request.now);
  final todos = <HomeTodo>[];
  for (final row in rows) {
    final school = row.school;
    final signin = school == null ? null : _freshSigninClass(school, request);
    if (signin != null && !signinPhase(signin, now).canOpenQr) {
      continue;
    }
    todos.add(
      formatHomeTodo(
        fromAgendaEntry(row),
        now: now,
        navigation: school == null
            ? null
            : agendaNavigation(fromAgendaNavigation(school.navigation)),
        signinAction: signin?.performAction(writesEnabled: true),
        signin: signin,
      ),
    );
  }
  return HomeTodoProjection(todos);
}

SigninClass? _freshSigninClass(
  BridgeSchoolAgendaItem item,
  HomeTodoRequest request,
) {
  final date = homeDateKey(homeCampusTime(request.now));
  if (item.navigation.feature != BridgeAgendaFeature.signin ||
      item.navigation.date != date) {
    return null;
  }
  return freshSigninClass(
    request.signinToday,
    courseId: item.navigation.courseId,
    date: date,
  );
}
