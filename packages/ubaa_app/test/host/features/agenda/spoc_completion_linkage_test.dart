import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_app/ui.dart';

import '../../support/host_harness.dart';

const _account = 'a1b2c3d4e5f678901234567890abcdef';
const _course = SpocCourse(courseId: 'spoc-c1', name: '编译原理');
const _assignmentId = 's-1';
const _title = '词法分析作业';

void main() {
  testWidgets('日程勾选 SPOC 作业后首页与课程同步移除待交，详情撤销后恢复', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final today = agendaDay(campusDate(DateTime.now()));
    final due = today.add(const Duration(days: 1, hours: 18));
    final agenda = _SpocAgenda(agendaTime(due));
    final client = FakeBridgeSessionClient(accountId: _account)
      ..savedSession = true
      ..fakeAgendaBackend = agenda
      ..onProjectHomeTodos = agenda.projectHomeTodos
      ..remoteSpocCourses = [_course]
      ..remoteCoreData[CoreSlotId.spocAssignments] =
          ReadResult<SpocAssignments>(
            resolvedRoute: ConnectionMode.direct,
            data: SpocAssignments(
              termCode: '2026-2027-1',
              assignments: [
                SpocAssignmentSummary(
                  courseId: _course.courseId,
                  courseName: _course.name,
                  assignmentId: _assignmentId,
                  title: _title,
                  dueTime: '${agendaDate(due)} 18:00:00',
                  submissionStatus: SpocSubmissionStatus.unsubmitted,
                  submissionStatusText: '未提交',
                ),
              ],
            ),
          );
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(id: _account, username: '合成账号'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> tap(Finder target) async {
      await tester.ensureVisible(target);
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    Future<void> tab(String name) => tap(find.byKey(ValueKey('tab-$name')));

    Future<void> checkStudy({required bool done}) async {
      await tab('学习');
      final quick = find.byKey(const ValueKey('course-hub-quick-assignments'));
      expect(quick, findsOneWidget);
      expect(
        find.descendant(of: quick, matching: find.text('1')),
        done ? findsNothing : findsOneWidget,
      );
      final course = find.byKey(
        const ValueKey('course-hub-course-kcid:spoc-c1'),
      );
      if (course.evaluate().isEmpty) await tap(find.text('其他课程（1）'));
      expect(find.text('1 项待交'), done ? findsNothing : findsOneWidget);
      await tap(course);
      expect(find.widgetWithText(Tab, done ? '作业' : '作业 1'), findsOneWidget);
      final folded = find.byKey(const ValueKey('course-hub-done'));
      if (done) {
        expect(find.text(_title), findsNothing);
        await tap(folded);
        expect(find.text('已完成'), findsOneWidget);
      } else {
        expect(folded, findsNothing);
        expect(find.text('未提交'), findsOneWidget);
      }
      expect(find.text(_title), findsOneWidget);
      await tap(find.byTooltip('返回'));
    }

    // 在切页前观察同一宿主的两份投影，防止重新进入学习页时的加载掩盖通知缺失。
    Future<void> checkChange({required bool done}) async {
      final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      expect(
        shell.host.courseHub!.value.allAssignments.single.agendaCompleted,
        done,
      );
      final home = shell.host.homeStateListenable!.value;
      final source = home.spocAssignments!.data!.data.assignments.single;
      expect(source.submissionStatus, SpocSubmissionStatus.unsubmitted);
      expect(
        home.todos.map((todo) => todo.id),
        done ? isEmpty : ['spoc:$_assignmentId'],
      );
      expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, done);
      await tab('首页');
      expect(find.text(_title), done ? findsNothing : findsOneWidget);
      await checkStudy(done: done);
    }

    expect(find.text(_title), findsOneWidget);
    await checkStudy(done: false);
    await tab('日程');
    expect(find.text(_title), findsOneWidget);
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isFalse);
    await tap(find.byType(Checkbox));
    await checkChange(done: true);

    await tab('日程');
    await tap(find.text(_title));
    await tap(find.text('标记未完成'));
    await checkChange(done: false);
    expect(client.writeOperations, isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}

/// 模拟 Bridge 边界：日程和首页共用一份覆盖记录，只有日程写入能改变它。
final class _SpocAgenda implements AgendaBackend {
  _SpocAgenda(this.due);

  final AgendaTime due;
  final _overlays = <(String, String), AgendaOverlay>{};

  @override
  Future<void> openAccount(String accountId) async {}

  @override
  Future<void> deactivate() async {}

  @override
  Future<AgendaOverlay?> overlay(SchoolAgendaKey key) async =>
      _overlays[(key.source, key.upstreamId)];

  @override
  Future<void> setOverlay(AgendaOverlayDraft value, AgendaTime now) async {
    _overlays[(value.key.source, value.key.upstreamId)] = AgendaOverlay(
      value: value,
      updatedAt: now,
      locallyModified: true,
    );
  }

  Future<AgendaEntry> _entry() async {
    final key = SchoolAgendaKey(source: 'spoc', upstreamId: _assignmentId);
    final value = (await overlay(key))?.value;
    final timing = AgendaTiming(kind: AgendaTimingKind.deadline, due: due);
    return AgendaEntry(
      school: SchoolAgendaItem(
        key: key,
        timing: timing,
        sortTime: due,
        title: _title,
        subtitle: _course.name,
        statusLabel: '未提交',
        upstreamStatus: AgendaUpstreamStatus(
          feature: AgendaFeature.spoc,
          completed: false,
          submission: AgendaSubmission.unsubmitted,
        ),
        navigation: AgendaNavigation(
          feature: AgendaFeature.spoc,
          courseId: _course.courseId,
          assignmentId: _assignmentId,
        ),
        homeTodo: true,
      ),
      timing: timing,
      sortTime: due,
      soon: false,
      completed:
          value != null &&
          value.completionOverride &&
          value.completedAt != null,
      hidden: false,
    );
  }

  @override
  Future<AgendaQueryResult> query(AgendaQuery query) async =>
      AgendaQueryResult(entries: [await _entry()], sources: const []);

  Future<List<HomeTodo>> projectHomeTodos(HomeTodoRequest request) async {
    final items =
        request.spocAssignments?.data?.data.assignments ??
        const <SpocAssignmentSummary>[];
    final entry = await _entry();
    return [
      for (final item in items)
        if (item.assignmentId == _assignmentId && !entry.completed)
          formatHomeTodo(entry, now: homeCampusTime(request.now)),
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
