import 'dart:async';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../assignments/backend.dart';

import 'package:ubaa_test_support/home_todos.dart';

/// 首页七来源合成数据，所有时间围绕本次运行；绝不使用学校账号或网络。
class HomeBackend extends CourseworkBackend {
  final signinQrTargets = <String>[];

  Future<SigninQr> fetchSigninQr(String courseId, Duration offset) async {
    signinQrTargets.add(courseId);
    return const SigninQr(content: '合成二维码', timestamp: 0);
  }

  @override
  Future<List<HomeTodo>> projectHomeTodoList() async {
    FeatureSnapshot snap(
      FeatureId feature, [
      FeatureQuery query = const FeatureQuery(),
    ]) {
      final res = data(feature, query);
      return FeatureSnapshot(
        feature: feature,
        status: res.isEmpty
            ? FeatureLoadStatus.empty
            : FeatureLoadStatus.success,
        summary: res.summary,
        overview: res.overview,
        details: res.details,
        resolvedRoute: res.resolvedRoute,
      );
    }

    final request = HomeTodoRequest(
      snapshots: {
        FeatureId.schedule: snap(FeatureId.schedule),
        FeatureId.spoc: snap(FeatureId.spoc),
        FeatureId.judge: snap(FeatureId.judge),
        FeatureId.bykc: snap(
          FeatureId.bykc,
          const FeatureQuery(view: FeatureQueryView.bykcChosenCourses),
        ),
        FeatureId.cgyy: snap(
          FeatureId.cgyy,
          const FeatureQuery(view: FeatureQueryView.cgyyOrders),
        ),
        FeatureId.signin: snap(FeatureId.signin),
        FeatureId.ygdk: snap(FeatureId.ygdk),
        FeatureId.exam: snap(FeatureId.exam),
      },
      now: DateTime.now(),
      currentWeek: const WeekPresentation(
        requestTerm: 'synthetic-term',
        responseTerm: 'synthetic-term',
        number: 12,
        current: true,
        startDate: '2026-03-23',
        endDate: '2026-03-29',
      ),
      reminder: const YgdkReminderSettings(enabled: true),
    );
    return projectHomeTodos(request);
  }

  Future<List<HomeTodo>> projectHomeTodos(HomeTodoRequest request) async {
    final projected = await homeTodoFixture(request);
    return [
      ...projected.todos,
      if (request.currentWeek != null && request.reminder.enabled)
        HomeTodo(
          id: 'synthetic-ygdk',
          feature: FeatureId.ygdk,
          title: '本周阳光打卡未达标',
          subtitle: '合成阳光进度',
          statusLabel: '待打卡',
          timeLabel: '合成截止',
          sortTime: request.now,
          navigation: const FeatureReadNavigation(
            feature: FeatureId.ygdk,
            query: FeatureQuery(),
          ),
        ),
    ];
  }

  HomeBackend({super.state}) {
    signedIn = true;
  }
  bool mixedRoutes = false;
  Completer<void>? pending;
  final failFeatures = <FeatureId>{};
  Future<FeatureResult> deliver(FeatureId feature, FeatureQuery query) async {
    if (pending case final gate?) await gate.future;
    if (failFeatures.contains(feature) ||
        (state == 'partial-error' && feature == FeatureId.cgyy)) {
      throw const BackendException(UbaaErrorCode.networkError);
    }
    return data(feature, query);
  }

  String title(String value) =>
      state == 'long' ? '$value 校园课程和近期学习任务的较长说明 校园课程和近期学习任务的较长说明' : value;
  final homeQueries = <(FeatureId, FeatureQuery)>[];
  final defaults = <FeatureId>[];
  // 产品按校园时间解读这些字段，不能用运行机器的本地时间。
  String time(int minutes) =>
      homeCampusTime(DateTime.now())
          .add(Duration(minutes: minutes))
          .toIso8601String()
          .substring(0, 19);
  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async {
    defaults.add(feature);
    return deliver(feature, const FeatureQuery());
  }

  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) async {
    homeQueries.add((feature, query));
    return deliver(feature, query);
  }

  FeatureResult data(FeatureId feature, FeatureQuery query) {
    if (state == 'empty' &&
        query.view != FeatureQueryView.scheduleTerms &&
        query.view != FeatureQueryView.scheduleWeeks) {
      return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
    }
    final details = <FeatureDetail>[];
    if (feature == FeatureId.schedule) {
      if (query.view == FeatureQueryView.scheduleTerms) {
        details.add(
          const FeatureDetail(
            title: '合成当前学期',
            presentation: TermPresentation(
              code: 'synthetic-term',
              selected: true,
              index: 1,
            ),
          ),
        );
      } else if (query.view == FeatureQueryView.scheduleWeeks) {
        final now = homeCampusTime(DateTime.now());
        final monday = DateTime(now.year, now.month, now.day - now.weekday + 1);
        for (final offset in [0, 7]) {
          details.add(
            FeatureDetail(
              title: '合成教学周',
              presentation: WeekPresentation(
                requestTerm: 'synthetic-term',
                responseTerm: 'synthetic-term',
                number: offset == 0 ? 12 : 13,
                current: offset == 0,
                startDate: homeDateKey(monday.add(Duration(days: offset))),
                endDate: homeDateKey(monday.add(Duration(days: offset + 6))),
              ),
            ),
          );
        }
      } else if (query.view == FeatureQueryView.scheduleWeek) {
        for (final day in [1, 2, 3, 4, 5, 6, 7]) {
          details.addAll([
            FeatureDetail(
              title: '合成上午课程',
              presentation: ScheduleCoursePresentation(
                courseCode: 'morning-$day',
                dayOfWeek: day,
                beginTime: '08:00',
                endTime: '09:30',
                place: '合成教室A',
              ),
            ),
            FeatureDetail(
              title: '合成下午课程',
              presentation: ScheduleCoursePresentation(
                courseCode: 'afternoon-$day',
                dayOfWeek: day,
                beginTime: '14:00',
                endTime: '15:30',
                place: '合成教室B',
              ),
            ),
          ]);
        }
      } else {
        details.addAll(const [
          FeatureDetail(
            title: '合成下午课程',
            subtitle: '合成课',
            presentation: TodayCoursePresentation(
              time: '14:00-15:30',
              place: '合成教室B',
            ),
          ),
          FeatureDetail(
            title: '合成上午课程',
            subtitle: '合成课',
            presentation: TodayCoursePresentation(
              time: '08:00-09:30',
              place: '合成教室A',
            ),
          ),
        ]);
      }
    } else if (feature == FeatureId.exam) {
      final start = time(90), end = time(150);
      details.add(
        FeatureDetail(
          title: title('合成考试待办'),
          presentation: ExamPresentation(
            arranged: true,
            date: start.substring(0, 10),
            startTime: start.substring(11),
            endTime: end.substring(11),
            place: '合成考场',
            seat: '12',
            taskId: 'synthetic-exam',
          ),
        ),
      );
    } else if (feature == FeatureId.spoc) {
      details.add(
        FeatureDetail(
          title: title('合成SPOC待办'),
          presentation: SpocAssignmentPresentation(
            courseId: 'spoc-c',
            courseName: '合成SPOC课',
            assignmentId: 'spoc-a',
            dueTime: time(180),
            status: AssignmentSubmissionStatus.unsubmitted,
            statusText: '未提交',
            isDetail: query.view == FeatureQueryView.spocDetail,
          ),
          readNavigation: const FeatureReadNavigation(
            feature: FeatureId.spoc,
            query: FeatureQuery(
              view: FeatureQueryView.spocDetail,
              assignmentId: 'spoc-a',
            ),
          ),
        ),
      );
    } else if (feature == FeatureId.judge) {
      details.add(
        FeatureDetail(
          title: title('合成希冀待办'),
          presentation: JudgeAssignmentPresentation(
            courseId: 'judge-c',
            courseName: '合成希冀课',
            assignmentId: 'judge-a',
            dueTime: time(120),
            totalProblems: 2,
            submittedCount: 1,
            status: AssignmentSubmissionStatus.partial,
            statusText: '部分完成',
            isDetail: query.view == FeatureQueryView.judgeDetail,
          ),
        ),
      );
    } else if (feature == FeatureId.bykc &&
        query.view == FeatureQueryView.bykcChosenCourses) {
      details.add(
        FeatureDetail(
          title: '合成博雅待办',
          presentation: BykcChosenPresentation(
            recordId: 10,
            courseId: 20,
            courseName: title('合成博雅待办'),
            courseStartDate: time(60),
            courseEndDate: time(120),
          ),
        ),
      );
    } else if (feature == FeatureId.bykc &&
        query.view == FeatureQueryView.bykcDetail) {
      details.add(
        FeatureDetail(
          title: title('合成博雅待办'),
          presentation: BykcCoursePresentation(
            id: 20,
            courseName: title('合成博雅待办'),
            status: BykcCourseStatus.selected,
            isDetail: true,
            courseStartDate: time(60),
            courseEndDate: time(120),
          ),
        ),
      );
    } else if (feature == FeatureId.cgyy &&
        query.view == FeatureQueryView.cgyyOrders) {
      details.add(
        FeatureDetail(
          title: '合成研讨室待办',
          presentation: CgyyOrderPresentation(
            id: 30,
            venueName: title('合成研讨室待办'),
            reservationStartDate: time(240),
            reservationEndDate: time(300),
            statusText: '合成已确认',
            orderStatus: 1,
            checkStatus: 2,
          ),
        ),
      );
    } else if (feature == FeatureId.signin) {
      details.add(
        FeatureDetail(
          title: '合成上课待办',
          presentation: SigninPresentation(
            courseId: 'signin-c',
            actionTarget: 'signin-target',
            classBeginTime: time(5),
            classEndTime: time(65),
            signStatus: 0,
          ),
          actions: const [
            SigninPerformAction(
              scheduleId: 'signin-target',
              eligibility: ActionEligibility.allowed,
            ),
          ],
        ),
      );
    } else if (feature == FeatureId.ygdk) {
      return const FeatureResult.success(
        overview: YgdkOverview(
          termCount: 15,
          weekCount: 3,
          classifyId: 3,
          classifyName: '合成体育',
          defaultItemId: 7,
          defaultItemName: '合成项目',
          records: YgdkHomeRecords(page: 1, size: 20),
        ),
        resolvedRoute: ConnectionMode.direct,
      );
    }
    if (state == 'many' &&
        feature == FeatureId.spoc &&
        query.view == FeatureQueryView.summary) {
      details.clear();
      for (var i = 1; i <= 42; i++) {
        details.add(
          FeatureDetail(
            title: '合成待办 $i',
            presentation: SpocAssignmentPresentation(
              courseId: 'many-c',
              courseName: '合成课程',
              assignmentId: 'many-$i',
              dueTime: time(180 + i),
              status: AssignmentSubmissionStatus.unsubmitted,
              statusText: '未提交',
            ),
          ),
        );
      }
    }
    return FeatureResult.success(
      details: details,
      resolvedRoute: mixedRoutes && feature == FeatureId.cgyy
          ? ConnectionMode.webvpn
          : ConnectionMode.direct,
    );
  }
}
