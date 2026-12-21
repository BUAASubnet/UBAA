import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart' hide YgdkOverview;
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

AgendaFailure bridgeAgendaFailure(BridgeAgendaFailure f) => switch (f) {
  BridgeAgendaFailure.unavailable => AgendaFailure.unavailable,
  BridgeAgendaFailure.invalidInput => AgendaFailure.invalidInput,
  BridgeAgendaFailure.corrupt => AgendaFailure.corrupt,
  BridgeAgendaFailure.unsupportedVersion => AgendaFailure.unsupportedVersion,
  BridgeAgendaFailure.inactive => AgendaFailure.inactive,
  BridgeAgendaFailure.superseded => AgendaFailure.superseded,
  BridgeAgendaFailure.capacity => AgendaFailure.capacity,
  BridgeAgendaFailure.busy => AgendaFailure.busy,
};

BridgeHomeAgendaInput bridgeHomeAgendaInputs(HomeTodoRequest request) {
  final collector = _AgendaCollector(homeDateKey(homeCampusTime(request.now)));
  for (final snapshot in request.snapshots.values) {
    if (!homeAgendaSource(snapshot)) continue;
    final query = snapshot.readContext?.query;
    for (final detail in snapshot.details) {
      collector.collectDetail(snapshot, detail, query);
    }
    final overview = snapshot.overview;
    if (snapshot.feature == FeatureId.ygdk &&
        (snapshot.evidence?.complete != false ||
            snapshot.evidence?.origin == DataOrigin.mixed) &&
        overview is YgdkOverview) {
      collector.ygdk.add(
        BridgeHomeYgdk(
          weekCount: overview.weekCount,
          termCount: overview.termCount ?? 0,
        ),
      );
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
    final p = detail.space ?? detail.presentation;
    switch ((snapshot.feature, p)) {
      case (FeatureId.bykc, BykcChosenPresentation p):
        bykc.add(_homeBykc(p));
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
      case (FeatureId.cgyy, CgyyOrderRecord p):
        cgyy.add(_homeCgyy(p));
      case (FeatureId.signin, SigninPresentation p):
        signin.add(_homeSignin(snapshot, p, detail.title, date));
      case (FeatureId.exam, ExamPresentation p) when p.arranged:
        exam.add(_homeExam(p, query, detail.title));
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

BridgeHomeBykc _homeBykc(BykcChosenPresentation p) => BridgeHomeBykc(
  courseId: p.courseId,
  title: p.courseName,
  teacher: p.courseTeacher,
  place: p.coursePosition,
  start: p.courseStartDate,
  end: p.courseEndDate,
  checkin: p.checkin,
  pass: p.pass,
);

BridgeHomeCgyy _homeCgyy(CgyyOrderRecord p) => BridgeHomeCgyy(
  orderId: p.id,
  venue: p.venueName,
  space: p.venueSpaceName,
  site: p.siteName,
  theme: p.activity?.theme,
  purpose: p.activity?.purposeTypeName,
  start: p.reservationStartDate,
  end: p.reservationEndDate,
  orderStatus: p.orderStatus,
  checkStatus: p.checkStatus,
);

BridgeHomeExam _homeExam(
  ExamPresentation p,
  FeatureQuery? query,
  String title,
) => BridgeHomeExam(
  term: p.requestTerm ?? query?.term ?? '',
  title: title,
  taskId: p.taskId,
  courseNo: p.courseNo,
  date: p.date,
  start: p.startTime,
  end: p.endTime,
  place: p.place,
  seat: p.seat,
  status: p.status,
);

BridgeHomeSignin _homeSignin(
  FeatureSnapshot snapshot,
  SigninPresentation course,
  String title,
  String today,
) => BridgeHomeSignin(
  fresh:
      snapshot.status == FeatureLoadStatus.success &&
      snapshot.evidence?.origin != DataOrigin.persisted &&
      snapshot.evidence?.complete != false,
  date:
      snapshot.evidence?.scopeDate ??
      (snapshot.updatedAt == null
          ? today
          : homeDateKey(homeCampusTime(snapshot.updatedAt!))),
  courseId: course.courseId,
  title: title,
  start: course.classBeginTime,
  end: course.classEndTime,
  signStatus: course.signStatus,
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
    FeatureId.exam =>
      query == null ||
          query.view == FeatureQueryView.summary ||
          query.view == FeatureQueryView.examArranged,
    FeatureId.bykc =>
      query == null || query.view == FeatureQueryView.bykcChosenCourses,
    FeatureId.cgyy =>
      query == null || query.view == FeatureQueryView.cgyyOrders,
    FeatureId.spoc ||
    FeatureId.judge ||
    FeatureId.signin ||
    FeatureId.ygdk => query == null || query.view == FeatureQueryView.summary,
    FeatureId.schedule ||
    FeatureId.grades ||
    FeatureId.classroom ||
    FeatureId.libbook ||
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
  final sunlightRoute = r.snapshots[FeatureId.ygdk]?.resolvedRoute;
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
    final detail = school == null ? null : _freshSigninDetail(school, request);
    final signin = detail?.presentation as SigninPresentation?;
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
        signinAction: detail == null ? null : _signinAction(detail, signin!),
        signin: signin,
      ),
    );
  }
  return HomeTodoProjection(todos);
}

FeatureDetail? _freshSigninDetail(
  BridgeSchoolAgendaItem item,
  HomeTodoRequest request,
) {
  final date = homeDateKey(homeCampusTime(request.now));
  if (item.navigation.feature != BridgeAgendaFeature.signin ||
      item.navigation.date != date) {
    return null;
  }
  return freshSigninDetail(
    request.snapshots[FeatureId.signin],
    courseId: item.navigation.courseId,
    date: date,
  );
}

SigninPerformAction? _signinAction(
  FeatureDetail detail,
  SigninPresentation presentation,
) {
  final actions = detail.actions.whereType<SigninPerformAction>().toList();
  if (actions.length != 1 ||
      actions.single.eligibility != ActionEligibility.allowed ||
      actions.single.scheduleId != presentation.actionTarget ||
      actions.single.scheduleId.trim().isEmpty) {
    return null;
  }
  return actions.single;
}
