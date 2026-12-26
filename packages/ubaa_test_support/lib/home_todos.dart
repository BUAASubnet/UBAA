import 'package:ubaa_app/domain.dart';

/// 界面测试的已投影结果替身：只搬运合成标题和导航，不实现学校筛选或时间算法。
Future<HomeTodoProjection> homeTodoFixture(
  HomeTodoRequest request, {
  bool visible = true,
  Map<String, String> statuses = const {},
}) async {
  final todos = <HomeTodo>[];
  if (visible) {
    if (request.spocAssignments case final spocSlot?) {
      final result = spocSlot.data;
      if (result != null) {
        for (final item in result.data.assignments) {
          if (item.readNavigation case final navigation?) {
            todos.add(
              HomeTodo(
                id: 'spoc:${item.title}',
                feature: FeatureId.spoc,
                title: item.title,
                subtitle: [
                  item.courseName,
                  item.teacherName,
                ].whereType<String>().join(' · '),
                statusLabel: statuses[item.title] ?? '',
                timeLabel: '明天 12:00 截止',
                sortTime: request.now,
                navigation: navigation,
              ),
            );
          }
        }
      }
    }
    if (request.judgeSummaries case final judgeSlot?) {
      final result = judgeSlot.data;
      if (result != null) {
        for (final item in result.data) {
          if (item.readNavigation() case final navigation?) {
            todos.add(
              HomeTodo(
                id: 'judge:${item.title}',
                feature: FeatureId.judge,
                title: item.title,
                subtitle: item.courseName,
                statusLabel: statuses[item.title] ?? '',
                timeLabel: '明天 12:00 截止',
                sortTime: request.now,
                navigation: navigation,
              ),
            );
          }
        }
      }
    }
    if (request.signinToday case final signinSlot?) {
      final result = signinSlot.data;
      if (result != null) {
        final online =
            !signinSlot.stale &&
            !signinSlot.isBusy &&
            signinSlot.issue == null &&
            result.partialError == null &&
            result.evidence?.origin != DataOrigin.persisted;
        for (final course in result.data) {
          if (course.signStatus == 1 &&
              (!online ||
                  signinPhase(course, homeCampusTime(request.now)) !=
                      SigninPhase.completedOpen)) {
            continue;
          }
          todos.add(
            HomeTodo(
              id: 'signin:${course.courseName}',
              feature: FeatureId.signin,
              title: course.courseName,
              subtitle: '合成来源',
              statusLabel: statuses[course.courseName] ?? '',
              timeLabel: '明天 12:00 截止',
              sortTime: request.now,
              navigation: const FeatureReadNavigation(
                feature: FeatureId.signin,
                query: FeatureQuery(view: FeatureQueryView.signinPending),
              ),
              signin: online ? course : null,
              signinAction: course.performAction(writesEnabled: online),
            ),
          );
        }
      }
    }
    if (request.cgyyOrders case final cgyySlot?) {
      final result = cgyySlot.data;
      if (result != null) {
        for (final order in result.data.content) {
          final title =
              order.venueName ?? order.theme ?? order.siteName ?? '研讨室预约';
          todos.add(
            HomeTodo(
              id: 'cgyy:$title',
              feature: FeatureId.cgyy,
              title: title,
              subtitle: order.venueSpaceName ?? '合成来源',
              statusLabel: statuses[title] ?? '',
              timeLabel: '明天 12:00 截止',
              sortTime: request.now,
              navigation: const FeatureReadNavigation(
                feature: FeatureId.cgyy,
                query: FeatureQuery(view: FeatureQueryView.cgyyOrders),
              ),
            ),
          );
        }
      }
    }
    if (request.bykcChosen case final bykcSlot?) {
      final result = bykcSlot.data;
      if (result != null) {
        for (final course in result.data) {
          todos.add(
            HomeTodo(
              id: 'bykc:${course.courseName}',
              feature: FeatureId.bykc,
              title: course.courseName,
              subtitle: course.courseTeacher ?? '合成来源',
              statusLabel: statuses[course.courseName] ?? '',
              timeLabel: '明天 12:00 截止',
              sortTime: request.now,
              navigation: FeatureReadNavigation(
                feature: FeatureId.bykc,
                query: FeatureQuery(
                  view: FeatureQueryView.bykcDetail,
                  courseId: '${course.courseId}',
                ),
              ),
            ),
          );
        }
      }
    }
    if (request.exams case final examsSlot?) {
      final result = examsSlot.data;
      if (result != null) {
        final term =
            result.evidence?.scopeTerm ?? request.currentWeek?.responseTerm;
        for (final exam in result.data.arranged) {
          todos.add(
            HomeTodo(
              id: 'exam:${exam.courseName}',
              feature: FeatureId.exam,
              title: exam.courseName,
              subtitle: exam.examPlace ?? '合成来源',
              statusLabel: statuses[exam.courseName] ?? '',
              timeLabel: '明天 12:00 截止',
              sortTime: request.now,
              navigation: FeatureReadNavigation(
                feature: FeatureId.exam,
                query: FeatureQuery(
                  view: FeatureQueryView.examArranged,
                  term: term,
                ),
              ),
            ),
          );
        }
      }
    }
  }
  return HomeTodoProjection(todos);
}
