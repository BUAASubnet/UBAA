import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/agenda/format.dart' show AgendaAccess;
import 'package:ubaa_ui/src/features/course_hub/entries.dart';
import 'package:ubaa_ui/src/features/course_hub/pages.dart';
import 'package:ubaa_ui/src/features/course_hub/study_landing.dart';
import 'package:ubaa_ui/src/features/coursework/assignment_content.dart';
import 'package:ubaa_ui/src/shared/loading.dart';
import 'package:ubaa_ui/src/write_callbacks.dart';
import '../../agenda/support.dart';

CourseHubAssignment assignment(
  String title, {
  bool judge = false,
  String name = '来源课程',
  String? courseName,
  String? due,
  bool done = false,
  bool detail = false,
}) {
  final status = done
      ? AssignmentSubmissionStatus.submitted
      : AssignmentSubmissionStatus.unsubmitted;
  return CourseHubAssignment(
    feature: judge ? FeatureId.judge : FeatureId.spoc,
    courseName: courseName,
    detail: FeatureDetail(
      title: title,
      presentation: judge
          ? JudgeAssignmentPresentation(
              courseId: 'judge',
              courseName: name,
              assignmentId: title,
              totalProblems: 1,
              submittedCount: 0,
              dueTime: due,
              status: status,
              statusText: '状态',
            )
          : SpocAssignmentPresentation(
              courseId: 'spoc',
              courseName: name,
              assignmentId: title,
              dueTime: due,
              status: status,
              statusText: '状态',
              isDetail: detail,
            ),
    ),
  );
}

CourseHubCourse course(
  String name, {
  bool scheduled = false,
  bool upcoming = false,
  List<CourseHubAssignment> items = const [],
}) => CourseHubCourse(
  key: name,
  name: name,
  courseCode: null,
  credit: null,
  teachers: const [],
  slots: [if (scheduled) const FeatureDetail(title: '排课')],
  nextClass: upcoming
      ? (
          start: DateTime.utc(2099),
          end: null,
          place: '实验室',
          beginSection: 1,
          endSection: 2,
        )
      : null,
  spocCourses: const [SpocCourse(courseId: 'spoc', name: '来源课程')],
  judgeLinks: const [(judgeCourseId: 'judge', name: '关联课程', linked: true)],
  assignments: items,
  exams: const [],
  grades: const [],
);

CourseHubSnapshot snapshot(
  List<CourseHubCourse> courses, {
  bool partial = false,
  List<CourseHubAssignment> all = const [],
}) => CourseHubSnapshot(
  courses: courses,
  allAssignments: all,
  sources: {
    for (final source in CourseHubSource.values)
      source: CourseHubSourceStatus(
        partial && source == CourseHubSource.judgeAssignments
            ? CourseHubSourceState.failed
            : CourseHubSourceState.ready,
      ),
  },
);

Future<void> show(WidgetTester tester, Widget child) =>
    tester.pumpWidget(MaterialApp(home: Scaffold(body: child)));

void main() {
  testWidgets('学习页只折叠未关联课表的课程，展开后可进入课程且刷新保留展开状态', (tester) async {
    var retries = 0;
    String? openedCourse;
    Future<void> landing(CourseHubSnapshot hub) => show(
      tester,
      CourseHubLanding(
        snapshot: hub,
        onOpenFeature: (_) {},
        onOpenCourse: (key) => openedCourse = key,
        onOpenAssignments: () {},
        onOpenSources: () {},
        onRefresh: () async {
          retries++;
        },
      ),
    );
    await landing(const CourseHubSnapshot());
    expect(find.byType(LoadingPlaceholder), findsOneWidget);
    expect(find.textContaining('还没有本学期课程'), findsNothing);
    await landing(
      const CourseHubSnapshot(
        sources: {
          CourseHubSource.schedule: CourseHubSourceStatus(
            CourseHubSourceState.notApplicable,
          ),
          CourseHubSource.spocCourses: CourseHubSourceStatus(
            CourseHubSourceState.ready,
          ),
          CourseHubSource.grades: CourseHubSourceStatus(
            CourseHubSourceState.notLoaded,
          ),
        },
      ),
    );
    expect(find.byType(LoadingPlaceholder), findsNothing);
    expect(find.textContaining('还没有本学期课程'), findsOneWidget);
    final courses = [
      course('独立'),
      course('已结课', scheduled: true),
      course('在读', scheduled: true, upcoming: true, items: [assignment('练习')]),
    ];
    for (final partial in [false, true]) {
      await landing(snapshot(courses, partial: partial));
      if (!partial) {
        expect(find.text('在读'), findsOneWidget);
        expect(find.text('已结课'), findsOneWidget);
        expect(find.text('独立'), findsNothing);
        expect(
          tester.getCenter(find.text('在读')).dy,
          lessThan(tester.getCenter(find.text('已结课')).dy),
        );
        await tester.tap(find.text('其他课程（1）'));
        await tester.pumpAndSettle();
      }
      final positions = [
        for (final name in ['在读', '已结课', '独立'])
          tester.getCenter(find.text(name)).dy,
      ];
      expect(positions[0], lessThan(positions[1]));
      expect(positions[1], lessThan(positions[2]));
      expect(find.text('1 项待交'), findsOneWidget);
      expect(find.textContaining('0 项待交'), findsNothing);
      expect(find.text('未关联课表'), findsOneWidget);
    }
    expect(find.textContaining('希冀作业暂未加载'), findsOneWidget);
    await tester.tap(find.text('重试'));
    expect(retries, 1);
    await tester.tap(find.text('独立'));
    expect(openedCourse, '独立');
    await tester.tap(find.text('其他课程（1）'));
    await tester.pumpAndSettle();
    expect(find.text('已结课'), findsOneWidget);
    expect(find.text('独立'), findsNothing);
    expect(find.text('在读'), findsOneWidget);
  });

  testWidgets('没有待交作业在课程作业与全部作业页居中醒目展示', (tester) async {
    final c = course('示例课程', scheduled: true);
    await show(
      tester,
      CourseHubCoursePage(
        snapshot: snapshot([c]),
        courseKey: c.key,
        onOpenAssignment: (_) {},
        onOpenFeature: (_) {},
      ),
    );
    final courseText = find.text('没有待交作业');
    expect(courseText, findsOneWidget);
    expect(
      tester.getCenter(courseText).dx,
      closeTo(tester.getSize(find.byType(CourseHubCoursePage)).width / 2, 1),
    );
    expect(
      tester.widget<Text>(courseText).style?.fontSize,
      greaterThanOrEqualTo(16),
    );

    await show(
      tester,
      CourseHubAssignmentsPage(
        snapshot: snapshot([c]),
        onOpenAssignment: (_) {},
      ),
    );
    final allText = find.text('没有待交作业');
    expect(allText, findsOneWidget);
    expect(
      tester.getCenter(allText).dx,
      closeTo(
        tester.getSize(find.byType(CourseHubAssignmentsPage)).width / 2,
        1,
      ),
    );
  });

  testWidgets('学习页在希冀后台更新时提示进度，课程列表仍可展开、滚动和点击', (tester) async {
    final courses = [
      course('在读', scheduled: true, upcoming: true),
      for (var i = 1; i <= 12; i++) course('其他课程 $i'),
    ];
    String? openedCourse;
    Future<void> landing(CourseHubSourceState judgeState) => show(
      tester,
      CourseHubLanding(
        snapshot: CourseHubSnapshot(
          courses: courses,
          sources: {
            CourseHubSource.judgeAssignments: CourseHubSourceStatus(judgeState),
          },
        ),
        onOpenFeature: (_) {},
        onOpenCourse: (key) => openedCourse = key,
        onOpenAssignments: () {},
        onOpenSources: () {},
        onRefresh: () async {},
      ),
    );
    final notice = find.text('正在更新希冀作业');
    await landing(CourseHubSourceState.notLoaded);
    expect(notice, findsNothing);

    await landing(CourseHubSourceState.loading);
    expect(notice, findsOneWidget);
    expect(find.byType(LoadingPlaceholder), findsNothing);
    expect(find.textContaining('希冀作业暂未加载'), findsNothing);
    await tester.tap(find.text('在读'));
    expect(openedCourse, '在读');
    await tester.tap(find.text('其他课程（12）'));
    await tester.pumpAndSettle();

    final scrollable = find.byType(Scrollable);
    final lastCourse = find.text('其他课程 12');
    await tester.drag(find.byType(ListView), const Offset(0, -350));
    await tester.pumpAndSettle();
    final position = tester.state<ScrollableState>(scrollable).position;
    expect(position.pixels, greaterThan(0));
    await tester.ensureVisible(lastCourse);
    await tester.pumpAndSettle();
    await tester.tap(lastCourse.hitTestable());
    expect(openedCourse, '其他课程 12');

    position.jumpTo(0);
    await landing(CourseHubSourceState.ready);
    expect(notice, findsNothing);
    expect(find.text('其他课程 1'), findsOneWidget);

    await landing(CourseHubSourceState.failed);
    expect(notice, findsNothing);
    expect(find.textContaining('希冀作业暂未加载'), findsOneWidget);
  });

  testWidgets('课程主页按来源显示待交，截止与已交分组折叠，信息页可取消关联', (tester) async {
    final items = [
      assignment('作业甲'),
      assignment('作业乙', judge: true),
      assignment('截止练习', due: '2000-01-01 08:00'),
      assignment('已交练习', done: true),
    ];
    (String, String, bool)? change;
    Future<void> page(List<CourseHubAssignment> rows, {bool partial = false}) =>
        show(
          tester,
          CourseHubCoursePage(
            snapshot: snapshot([course('合成', items: rows)], partial: partial),
            courseKey: '合成',
            onOpenAssignment: (_) {},
            onOpenFeature: (_) {},
            onSetJudgeLink: (key, id, linked) async {
              change = (key, id, linked);
            },
          ),
        );
    await page(items);
    expect(find.textContaining('没有出现在课表里'), findsOneWidget);
    for (final title in [
      'SPOC 作业 · 1',
      '希冀作业 · 1',
      '作业甲',
      '作业乙',
      '已截止未交（1）',
      '已提交（1）',
    ]) {
      expect(find.text(title), findsOneWidget);
    }
    expect(find.text('截止练习'), findsNothing);
    expect(find.text('已交练习'), findsNothing);
    await page([], partial: true);
    expect(find.text('没有待交作业'), findsNothing);
    expect(find.text('已加载的作业里没有待交项'), findsOneWidget);
    expect(find.text('希冀作业未加载完整'), findsNothing);
    await tester.tap(find.text('信息'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('course-hub-judge-judge')));
    expect(change, ('合成', 'judge', false));
  });

  testWidgets('目录与希冀来源未读全时不能把尚未关联误报成没有待交', (tester) async {
    const local = CourseHubCourse(
      key: 'local',
      name: '排课',
      courseCode: 'A',
      credit: null,
      teachers: [],
      slots: [FeatureDetail(title: '排课')],
      nextClass: null,
      spocCourses: [],
      judgeLinks: [],
      assignments: [],
      exams: [],
      grades: [],
    );
    await show(
      tester,
      CourseHubCoursePage(
        snapshot: const CourseHubSnapshot(
          courses: [local],
          sources: {
            CourseHubSource.spocCourses: CourseHubSourceStatus(
              CourseHubSourceState.failed,
            ),
            CourseHubSource.judgeAssignments: CourseHubSourceStatus(
              CourseHubSourceState.failed,
            ),
          },
        ),
        courseKey: 'local',
        onOpenAssignment: (_) {},
        onOpenFeature: (_) {},
      ),
    );
    expect(find.text('没有待交作业'), findsNothing);
    expect(find.text('已加载的作业里没有待交项'), findsOneWidget);
    expect(find.textContaining('未加载完整'), findsNothing);
  });

  testWidgets('全部作业按课程筛选，未归属项使用来源课程名', (tester) async {
    final items = [
      assignment('已归属', courseName: '本课'),
      assignment('未归属', name: '独立来源'),
    ];
    await show(
      tester,
      CourseHubAssignmentsPage(
        snapshot: snapshot([], all: items),
        onOpenAssignment: (_) {},
      ),
    );
    expect(find.text('独立来源 · SPOC'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, '独立来源'));
    await tester.pump();
    expect(find.text('已归属'), findsNothing);
    expect(find.text('未归属'), findsOneWidget);
  });

  testWidgets('全部作业筛选沿用快照课程顺序，未归属项按名称排在末尾', (tester) async {
    await show(
      tester,
      CourseHubAssignmentsPage(
        snapshot: snapshot(
          [course('D 课程'), course('无作业课程'), course('B 课程')],
          all: [
            assignment('作业一', name: 'C 来源', due: '2099-01-01'),
            assignment('作业二', courseName: 'B 课程', due: '2099-01-02'),
            assignment('作业三', name: 'A 来源', due: '2099-01-03'),
            assignment('作业四', courseName: 'D 课程', due: '2099-01-04'),
          ],
        ),
        onOpenAssignment: (_) {},
      ),
    );
    expect(
      tester
          .widgetList<ChoiceChip>(find.byType(ChoiceChip))
          .map((chip) => (chip.label as Text).data),
      ['全部课程', 'D 课程', 'B 课程', 'A 来源', 'C 来源'],
    );
  });

  testWidgets('作业列表分组标题与详情课程链接打开同一门课', (tester) async {
    final opened = <String>[];
    for (final detail in [false, true]) {
      await show(
        tester,
        CourseHubEntries(
          snapshot: snapshot([course('课程键')]),
          open: opened.add,
          term: 'term',
          child: AssignmentContent(
            details: [assignment('练习', detail: detail).detail],
          ),
        ),
      );
      await tester.tap(
        find.byKey(
          ValueKey(
            detail ? 'assignment-detail-course' : 'assignment-course-来源课程',
          ),
        ),
      );
    }
    expect(opened, ['课程键', '课程键']);
  });

  testWidgets('SPOC 原详情保留文件提交确认，取消与完成后都释放暂存文件句柄', (tester) async {
    const action = SpocSubmitAction(
      courseId: 'spoc',
      assignmentId: 'task',
      allowedExtensions: ['pdf'],
    );
    var released = 0;
    final file = SpocSubmitFile(
      path: 'selected_uuid',
      name: '合成作业.pdf',
      release: () async => released++,
    );
    final submitted = <SpocSubmitInput>[];
    await show(
      tester,
      AssignmentContent(
        details: [
          FeatureDetail(
            title: '文件练习',
            presentation: assignment('task', detail: true).detail.presentation,
            actions: const [action],
          ),
        ],
        pickSpocSubmitFile: () async => file,
        onSpocSubmitWrite: (input) async => submitted.add(input),
      ),
    );
    for (final confirm in [false, true]) {
      final button = find.widgetWithText(FilledButton, '提交作业');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(submitted, isEmpty);
      expect(find.textContaining(file.name), findsOneWidget);
      await tester.tap(find.text(confirm ? '确认提交' : '取消'));
      await tester.pumpAndSettle();
    }
    expect(submitted.single.action, same(action));
    expect(submitted.single.file, same(file));
    expect(released, 2);

    var throwingSubmit = false;
    await show(
      tester,
      AssignmentContent(
        details: [
          FeatureDetail(
            title: '文件练习',
            presentation: assignment('task', detail: true).detail.presentation,
            actions: const [action],
          ),
        ],
        pickSpocSubmitFile: () async => file,
        onSpocSubmitWrite: (_) async {
          throwingSubmit = true;
          throw const UiError(
            code: UbaaErrorCode.networkError,
            title: '网络异常',
            message: '提交失败',
          );
        },
      ),
    );
    final button = find.widgetWithText(FilledButton, '提交作业');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认提交'));
    await tester.pumpAndSettle();
    expect(throwingSubmit, isTrue);
    expect(released, 3);
  });

  testWidgets('课程作业页区分加载中与未加载完整，加载中不弹重试告警', (tester) async {
    await show(
      tester,
      CourseHubCoursePage(
        snapshot: CourseHubSnapshot(
          courses: [course('合成')],
          sources: const {
            CourseHubSource.spocCourses: CourseHubSourceStatus(
              CourseHubSourceState.ready,
            ),
            CourseHubSource.spocAssignments: CourseHubSourceStatus(
              CourseHubSourceState.ready,
            ),
            CourseHubSource.judgeAssignments: CourseHubSourceStatus(
              CourseHubSourceState.loading,
            ),
          },
        ),
        courseKey: '合成',
        onOpenAssignment: (_) {},
        onOpenFeature: (_) {},
        onRefresh: () async {},
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('正在更新希冀作业'), findsOneWidget);
    expect(find.textContaining('未加载完整'), findsNothing);
    expect(find.text('重试'), findsNothing);
    expect(find.text('没有待交作业'), findsNothing);
    expect(find.text('已加载的作业里没有待交项'), findsOneWidget);
  });

  testWidgets('全部作业页同时有加载中与失败来源时分别提示，不把加载中算进重试告警', (tester) async {
    await show(
      tester,
      CourseHubAssignmentsPage(
        snapshot: const CourseHubSnapshot(
          sources: {
            CourseHubSource.spocAssignments: CourseHubSourceStatus(
              CourseHubSourceState.failed,
            ),
            CourseHubSource.judgeAssignments: CourseHubSourceStatus(
              CourseHubSourceState.loading,
            ),
          },
        ),
        onOpenAssignment: (_) {},
        onRefresh: () async {},
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('正在更新希冀作业'), findsOneWidget);
    expect(find.textContaining('SPOC 作业加载失败'), findsOneWidget);
    expect(find.textContaining('希冀作业加载失败'), findsNothing);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('没有待交作业'), findsNothing);
    expect(find.text('已加载的作业里没有待交项'), findsOneWidget);
  });

  testWidgets('课表仍在加载时可浏览其他课程，关联完成后移入课表课程列表', (tester) async {
    Future<void> landing(CourseHubSnapshot hub) => show(
      tester,
      CourseHubLanding(
        snapshot: hub,
        onOpenFeature: (_) {},
        onOpenCourse: (_) {},
        onOpenAssignments: () {},
        onOpenSources: () {},
        onRefresh: () async {},
      ),
    );

    await landing(
      CourseHubSnapshot(
        courses: [course('仅SPOC课程')],
        sources: const {
          CourseHubSource.schedule: CourseHubSourceStatus(
            CourseHubSourceState.loading,
          ),
          CourseHubSource.spocCourses: CourseHubSourceStatus(
            CourseHubSourceState.ready,
          ),
        },
      ),
    );
    expect(find.byType(LoadingPlaceholder), findsNothing);
    await tester.tap(find.text('其他课程（1）'));
    await tester.pumpAndSettle();
    expect(find.text('仅SPOC课程'), findsOneWidget);

    await landing(
      CourseHubSnapshot(
        courses: [course('仅SPOC课程', scheduled: true)],
        sources: const {
          CourseHubSource.schedule: CourseHubSourceStatus(
            CourseHubSourceState.ready,
          ),
          CourseHubSource.spocCourses: CourseHubSourceStatus(
            CourseHubSourceState.ready,
          ),
        },
      ),
    );
    expect(find.byType(LoadingPlaceholder), findsNothing);
    expect(find.text('仅SPOC课程'), findsOneWidget);
  });

  group('课程中心自建待办展示与交互', () {
    AgendaEntry localTodo(
      String id,
      String title, {
      required String courseKey,
      String courseName = '合成',
      String? due,
      bool completed = false,
      String? location,
    }) {
      final dueTime = due == null
          ? null
          : AgendaTime(rfc3339: due, timezone: 'Asia/Shanghai');
      return AgendaEntry(
        local: AgendaOccurrence(
          itemId: id,
          recurrenceId: due ?? 'undated',
          content: AgendaContent(
            kind: AgendaKind.task,
            title: title,
            location: location,
            courseKey: courseKey,
            courseName: courseName,
            allDay: false,
            due: dueTime,
          ),
          completedAt: completed
              ? AgendaTime(
                  rfc3339: '2026-09-07T10:00:00+08:00',
                  timezone: 'Asia/Shanghai',
                )
              : null,
          overridden: false,
        ),
        timing: dueTime == null
            ? AgendaTiming(kind: AgendaTimingKind.undated)
            : AgendaTiming(kind: AgendaTimingKind.deadline, due: dueTime),
        sortTime: dueTime,
        soon: false,
        completed: completed,
        hidden: false,
      );
    }

    CourseHubCourse courseWithLocal(
      String name, {
      List<CourseHubAssignment> items = const [],
      List<AgendaEntry> localTodos = const [],
    }) => CourseHubCourse(
      key: name,
      name: name,
      courseCode: null,
      credit: null,
      teachers: const [],
      slots: const [FeatureDetail(title: '排课')],
      nextClass: null,
      spocCourses: const [SpocCourse(courseId: 'spoc', name: '来源课程')],
      judgeLinks: const [],
      assignments: items,
      exams: const [],
      grades: const [],
      localTodos: localTodos,
    );

    testWidgets('课程主页展示自建待办分组、计数、折叠区，并支持直接勾选完成与详情编辑', (tester) async {
      final memory = MemoryAgenda();
      final service = AgendaService(memory);
      await service.openAccount('synthetic');

      final pendingDue = AgendaTime(
        rfc3339: '2099-01-05T20:00:00+08:00',
        timezone: 'Asia/Shanghai',
      );
      memory.items['t-pending'] = AgendaItem(
        id: 't-pending',
        content: AgendaContent(
          kind: AgendaKind.task,
          title: '复习笔记',
          location: '图书馆',
          courseKey: '合成',
          courseName: '合成',
          allDay: false,
          due: pendingDue,
        ),
        exdates: const [],
        overrides: const [],
        completions: const [],
        createdAt: pendingDue,
        updatedAt: pendingDue,
        locallyModified: true,
      );

      final localItems = [
        localTodo(
          't-pending',
          '复习笔记',
          courseKey: '合成',
          due: '2099-01-05T20:00:00+08:00',
          location: '图书馆',
        ),
        localTodo(
          't-overdue',
          '过期自建待办',
          courseKey: '合成',
          due: '2000-01-01T08:00:00+08:00',
        ),
        localTodo('t-done', '已完成自建待办', courseKey: '合成', completed: true),
      ];
      var changed = 0;
      final hub = snapshot([
        courseWithLocal(
          '合成',
          items: [assignment('SPOC作业')],
          localTodos: localItems,
        ),
      ]);
      final hubNotifier = ValueNotifier(hub);
      addTearDown(hubNotifier.dispose);

      await show(
        tester,
        CourseHubCoursePage(
          snapshot: hub,
          courseKey: '合成',
          onOpenAssignment: (_) {},
          onOpenFeature: (_) {},
          agendaAccess: AgendaAccess(
            service: service,
            onChanged: () => changed++,
          ),
          courseHub: hubNotifier,
        ),
      );

      expect(find.text('作业 2'), findsOneWidget);
      expect(find.text('SPOC 作业 · 1'), findsOneWidget);
      expect(find.text('自建待办 · 1'), findsOneWidget);
      expect(find.text('复习笔记'), findsOneWidget);
      expect(find.text('已截止未完成（1）'), findsOneWidget);
      expect(find.text('已完成（1）'), findsOneWidget);
      expect(find.text('过期自建待办'), findsNothing);
      expect(find.text('已完成自建待办'), findsNothing);

      await tester.tap(
        find.byKey(
          const ValueKey(
            'course-hub-local-todo-check-t-pending:2099-01-05T20:00:00+08:00',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(changed, 1);
      expect(
        memory.items['t-pending']!.completions.single.completedAt,
        isNotNull,
      );

      await tester.tap(find.text('复习笔记'));
      await tester.pumpAndSettle();
      expect(find.text('编辑事项'), findsOneWidget);
      await tester.tap(find.text('编辑事项'));
      await tester.pumpAndSettle();
      expect(find.text('编辑事项'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('agenda-editor-course'), skipOffstage: false),
        findsOneWidget,
      );
      await service.dispose();
    });

    testWidgets('全部作业页展示自建待办并支持按课程筛选，学习页统计待完成自建待办数量', (tester) async {
      final localA = localTodo(
        'ta',
        '课程甲待办',
        courseKey: '课程甲',
        courseName: '课程甲',
        due: '2099-01-02T12:00:00+08:00',
      );
      final localB = localTodo(
        'tb',
        '课程乙待办',
        courseKey: '课程乙',
        courseName: '课程乙',
      );
      final spocA = assignment('SPOC作业甲', courseName: '课程甲');
      final courses = [
        courseWithLocal('课程甲', items: [spocA], localTodos: [localA]),
        courseWithLocal('课程乙', localTodos: [localB]),
      ];
      final hub = CourseHubSnapshot(
        courses: courses,
        allAssignments: [spocA],
        allLocalTodos: [localA, localB],
        sources: {
          for (final s in CourseHubSource.values)
            s: const CourseHubSourceStatus(CourseHubSourceState.ready),
        },
      );

      await show(
        tester,
        CourseHubLanding(
          snapshot: hub,
          onOpenFeature: (_) {},
          onOpenCourse: (_) {},
          onOpenAssignments: () {},
          onOpenSources: () {},
          onRefresh: () async {},
        ),
      );
      expect(find.text('3'), findsOneWidget);
      expect(find.text('2 项待交'), findsOneWidget);
      expect(find.text('1 项待交'), findsOneWidget);

      await show(
        tester,
        CourseHubAssignmentsPage(snapshot: hub, onOpenAssignment: (_) {}),
      );
      expect(find.text('自建待办 · 2'), findsOneWidget);
      expect(find.text('课程甲 · 自建待办'), findsOneWidget);
      expect(find.text('课程乙 · 自建待办'), findsOneWidget);
      expect(find.text('课程甲待办'), findsOneWidget);
      expect(find.text('课程乙待办'), findsOneWidget);

      await tester.tap(find.widgetWithText(ChoiceChip, '课程乙'));
      await tester.pump();
      expect(find.text('课程甲待办'), findsNothing);
      expect(find.text('课程乙待办'), findsOneWidget);
    });

    testWidgets('日程标记完成的作业在学习页、课程主页与全部作业中不再计为待交且显示已完成', (tester) async {
      final doneSpoc = CourseHubAssignment(
        feature: FeatureId.spoc,
        courseKey: '课程甲',
        courseName: '课程甲',
        agendaCompleted: true,
        detail: const FeatureDetail(
          title: '已完成SPOC作业',
          presentation: SpocAssignmentPresentation(
            courseId: 'spoc',
            courseName: '课程甲',
            assignmentId: 's-done',
            dueTime: '2099-01-03 23:59:00',
            status: AssignmentSubmissionStatus.unsubmitted,
            statusText: '未提交',
          ),
        ),
      );
      final pendingJudge = CourseHubAssignment(
        feature: FeatureId.judge,
        courseKey: '课程甲',
        courseName: '课程甲',
        detail: FeatureDetail(
          title: '未完成希冀作业',
          presentation: JudgeAssignmentPresentation(
            courseId: 'j-1',
            courseName: '课程甲',
            assignmentId: 'j-open',
            dueTime: '2099-01-04 23:59:00',
            totalProblems: 1,
            submittedCount: 0,
            status: AssignmentSubmissionStatus.unsubmitted,
            statusText: '未提交',
          ),
        ),
      );
      final hub = CourseHubSnapshot(
        courses: [
          courseWithLocal('课程甲', items: [doneSpoc, pendingJudge]),
        ],
        allAssignments: [doneSpoc, pendingJudge],
        sources: {
          for (final s in CourseHubSource.values)
            s: const CourseHubSourceStatus(CourseHubSourceState.ready),
        },
      );

      await show(
        tester,
        CourseHubLanding(
          snapshot: hub,
          onOpenFeature: (_) {},
          onOpenCourse: (_) {},
          onOpenAssignments: () {},
          onOpenSources: () {},
          onRefresh: () async {},
        ),
      );
      expect(find.text('1'), findsOneWidget);
      expect(find.text('1 项待交'), findsOneWidget);

      await show(
        tester,
        CourseHubCoursePage(
          snapshot: hub,
          courseKey: '课程甲',
          onOpenAssignment: (_) {},
          onOpenFeature: (_) {},
        ),
      );
      expect(find.text('作业 1'), findsOneWidget);
      expect(find.text('未完成希冀作业'), findsOneWidget);
      expect(find.text('已完成SPOC作业'), findsNothing);
      await tester.tap(find.byKey(const ValueKey('course-hub-done')));
      await tester.pumpAndSettle();
      expect(find.text('已完成SPOC作业'), findsOneWidget);
      expect(find.text('已完成'), findsOneWidget);

      await show(
        tester,
        CourseHubAssignmentsPage(snapshot: hub, onOpenAssignment: (_) {}),
      );
      expect(find.text('未完成希冀作业'), findsOneWidget);
      expect(find.text('已完成SPOC作业'), findsNothing);
      await tester.tap(find.text('已提交与其他（1）'));
      await tester.pumpAndSettle();
      expect(find.text('已完成SPOC作业'), findsOneWidget);
      expect(find.text('已完成'), findsOneWidget);
    });
  });
}
