import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/app/home.dart';
import 'package:ubaa_ui/src/features/agenda/view.dart';
import 'package:ubaa_ui/src/features/assistant/entry.dart';
import 'package:ubaa_ui/src/features/classroom/content.dart';
import 'package:ubaa_ui/src/features/course_hub/assignments_page.dart';
import 'package:ubaa_ui/src/features/coursework/assignment_content.dart';
import 'package:ubaa_ui/src/features/exam/timeline.dart';
import 'package:ubaa_ui/src/features/schedule/content.dart';
import 'package:ubaa_ui/src/theme.dart';

import 'package:ubaa_ui/src/features/course_hub/course_page.dart';
import 'package:ubaa_ui/src/features/cgyy/detail_list.dart';
import 'package:ubaa_ui/src/common/detail_paging.dart';
import 'package:ubaa_ui/src/write/cgyy/draft.dart';
import '../../app/course_hub/course_hub_pages_test.dart' show course;
import '../../agenda/flow_test.dart' show opened;
import '../../agenda/support.dart' show MemoryAgenda;
import '../../agenda/view/interactions_test.dart' show addItem;

class _Service extends Fake implements AiService {
  @override
  bool sensitiveInput(String text) => text.contains('演示凭据值');
  bool configured = true;
  bool confirmed = true;
  int saves = 0;
  @override
  Future<void> save(AiModelProfile profile, String? apiKey) async {
    expect(apiKey, isNull);
    confirmed = profile.consentConfirmed;
    saves++;
  }

  int created = 0;
  final prompts = <String>[];
  AiTurnTools? lastTools;

  @override
  Future<List<AiModelProfile>> profiles() async => [
    if (configured)
      AiModelProfile(
        consentConfirmed: confirmed,
        id: 'a',
        name: '常用服务',
        baseUrl: 'https://one.example.org',
        model: 'model-a',
      ),
  ];

  @override
  Future<String> createConversation(
    String title, {
    required String serviceId,
  }) async {
    created++;
    return 'saved';
  }

  @override
  Stream<String> chat(
    String prompt, {
    List<AiImageAttachment> images = const [],
    required AiModelProfile expectedProfile,
    String? conversationId,
    AiTurnTools? tools,
  }) {
    expect(expectedProfile.consentConfirmed, isTrue);
    lastTools = tools;
    prompts.add(prompt);
    return Stream.value('收到');
  }
}

final _suggestion = find.byKey(const ValueKey('assistant-suggestion'));

Future<void> _show(WidgetTester tester, _Service service, Widget page) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      localizationsDelegates: UbaaTheme.localizationsDelegates,
      supportedLocales: UbaaTheme.supportedLocales,
      locale: UbaaTheme.locale,
      home: AssistantEntry(
        service: service,
        child: Scaffold(body: page),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _inspect(
  WidgetTester tester,
  _Service service,
  List<String> expected, {
  Finder? button,
}) async {
  final target = button ?? _suggestion;
  expect(target, findsOneWidget);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
  final draft = tester
      .widget<TextField>(find.byType(TextField))
      .controller!
      .text;
  for (final text in expected) {
    expect(draft, contains(text));
  }
  expect(draft, isNot(contains('私密')));
  expect(service.prompts, isEmpty);
  expect(service.created, 0);
}

Widget _home(int hours, {bool withCourse = false, bool cleared = false}) {
  final now = DateTime(2026, 11, 5, 9);
  final due = now.add(Duration(hours: hours));
  return HomeView(
    state: HomeState(
      now: DateTime.utc(2026, 11, 5, 1),
      sources: const {},
      projected: true,
      todos: [
        if (!cleared)
          HomeTodo(
            id: 'id',
            feature: FeatureId.spoc,
            title: '私密标题',
            subtitle: '私密课程',
            statusLabel: '待完成',
            timeLabel: '截止时间',
            sortTime: due,
            deadline: due,
          ),
      ],
      schedule: HomeScheduleState(
        date: '2026-11-05',
        snapshot: FeatureSnapshot(
          feature: FeatureId.schedule,
          status: withCourse
              ? FeatureLoadStatus.success
              : FeatureLoadStatus.empty,
          details: [
            if (withCourse)
              FeatureDetail(
                title: '离散数学',
                presentation: const TodayCoursePresentation(
                  time: '13:30-15:05',
                  place: '私密教室',
                ),
              ),
          ],
        ),
      ),
    ),
    homeClock: Clock.fixed(DateTime.utc(2026, 11, 5, 1)),
    visible: true,
    onFeatureTap: (_) {},
    onRetryFeature: (_) async {},
    onRefresh: () async {},
    onTodoTap: (_) {},
  );
}

Widget _rooms(int campus) => ClassroomContent(
  query: FeatureQuery(campus: campus, date: DateTime(2099, 3, 5)),
  details: [
    FeatureDetail(
      title: '私密教室',
      space: const ClassroomRecord(
        roomId: 'id',
        floorId: 'F',
        floorName: '私密楼',
        availableSections: '1,3',
        queryDate: '2099-03-05',
        campus: 2,
      ),
    ),
  ],
);

void main() {
  testWidgets('首页建议打开旧服务，取消不发送，重新提问同意后只升级一次', (tester) async {
    final service = _Service()..confirmed = false;
    await _show(tester, service, _home(2, withCourse: true));
    final suggestion = find.textContaining('13:30 上课前');
    await tester.ensureVisible(suggestion);
    await tester.tap(suggestion);
    await tester.pumpAndSettle();
    expect(find.text('允许助手使用校园资料'), findsOneWidget);
    expect(find.textContaining('https://one.example.org'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(service.saves, 0);
    expect(service.created, 0);
    expect(service.prompts, isEmpty);
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('同意并启用'));
    await tester.pumpAndSettle();
    expect(service.prompts.single, contains('离散数学'));
    await tester.enterText(find.byType(TextField), '追问');
    await tester.pump();
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    expect(service.prompts.last, '追问');
    expect(service.saves, 1);
  });

  testWidgets('首页根据当前课表和任务变化建议预习，课堂地点不进草稿', (tester) async {
    final service = _Service();
    await _show(tester, service, _home(2, withCourse: true));
    await _inspect(tester, service, [
      '离散数学',
      '13:30',
      '1 项',
    ], button: find.textContaining('13:30 上课前'));
  });
  testWidgets('新待办不重复，忽略和完成后撤下建议', (tester) async {
    final service = _Service();
    await _show(tester, service, _home(24, cleared: true));
    await _show(tester, service, _home(24));
    expect(find.textContaining('新增待办，'), findsOneWidget);
    await tester.tap(find.byTooltip('忽略这条建议'));
    await tester.pumpAndSettle();
    await _show(tester, service, _home(24));
    expect(find.textContaining('新增待办'), findsNothing);
    await _show(tester, service, _home(25));
    expect(find.textContaining('截止推迟'), findsOneWidget);
    await _show(tester, service, _home(25, cleared: true));
    expect(find.textContaining('截止推迟'), findsNothing);
  });
  testWidgets('首页依据同一待办变更调整计划，日常重建不重复提示', (tester) async {
    final service = _Service();
    await _show(tester, service, _home(120));
    expect(find.textContaining('截止提前'), findsNothing);
    await _show(tester, service, _home(72));
    await _show(tester, service, _home(72));
    await _inspect(tester, service, [
      '11-10',
      '11-08',
      '09:00',
    ], button: find.textContaining('截止提前'));
  });
  testWidgets('切换账号不比较两位用户的同编号待办', (tester) async {
    await _show(tester, _Service(), _home(72));
    await _show(tester, _Service(), _home(24));
    expect(find.textContaining('截止提前'), findsNothing);
  });
  testWidgets('课程问题只带课程和待交数，不带教师地点或其他课程', (tester) async {
    final service = _Service();
    await _show(
      tester,
      service,
      CourseHubCoursePage(
        snapshot: CourseHubSnapshot(
          courses: [
            CourseHubCourse(
              key: '高等数学',
              name: '高等数学',
              courseCode: null,
              credit: null,
              teachers: const ['私密教师'],
              slots: const [],
              nextClass: (
                start: DateTime.utc(2099, 1, 1, 23, 30),
                end: null,
                place: '私密教室',
                beginSection: 1,
                endSection: 2,
              ),
              spocCourses: const [],
              judgeLinks: const [],
              assignments: const [],
              exams: const [],
              grades: const [],
            ),
            course('私密其他课'),
          ],
        ),
        courseKey: '高等数学',
        onOpenAssignment: (_) {},
        onOpenFeature: (_) {},
      ),
    );
    await _inspect(tester, service, ['高等数学', '0 项', '2099-01-02 07:30']);
  });
  for (final embedded in [false, true]) {
    testWidgets('预约只带日期和时段，不引入地点和预约主题（日期在详情中：$embedded）', (tester) async {
      final service = _Service();
      final draft = CgyyFormDraft();
      addTearDown(draft.dispose);
      await _show(
        tester,
        service,
        CgyyDetailList(
          details: [
            FeatureDetail(
              title: '私密预约',
              space: CgyyOrderRecord(
                id: 123,
                statusText: '已预约',
                activity: (
                  theme: '私密主题',
                  purposeTypeName: null,
                  joinerNum: null,
                ),
                reservationDate: embedded ? null : '2099-04-01',
                reservationDateDetail: embedded
                    ? '2099-04-01 09:00–10:00'
                    : '私密教室 09:00-10:00',
              ),
            ),
          ],
          paging: const FeatureDetailPaging(),
          filter: '',
          formContext: CgyyFormContext(draft: draft),
          writesEnabled: false,
          query: embedded
              ? FeatureQuery()
              : FeatureQuery(view: FeatureQueryView.cgyyOrderDetail),
        ),
      );
      await _inspect(tester, service, ['2099-04-01', '09:00', '10:00']);
    });
  }
  testWidgets('从具体日程打开问题，保留时段和冲突数，排除标题', (tester) async {
    final backend = MemoryAgenda();
    final agenda = await opened(backend);
    await addItem(agenda, '私密事项', AgendaKind.event);
    final service = _Service();
    await _show(
      tester,
      service,
      AgendaView(
        service: agenda,
        scopeKey: 1,
        route: ConnectionMode.direct,
        term: 'synthetic',
        display: AgendaDisplayOptions(now: DateTime(2026, 11, 5, 9)),
        onOpenSchool: (_) {},
      ),
    );
    await tester.tap(find.text('私密事项').first);
    await tester.pumpAndSettle();
    await _inspect(tester, service, [
      '11-05',
      '09:00',
      '10:00',
      '冲突',
    ], button: find.text('问助手如何安排这项日程'));
  });
  testWidgets('首页只提示预览中的近期截止项，修改后手动发送，不附带校园权限', (tester) async {
    final service = _Service();
    await _show(tester, service, _home(120));
    expect(_suggestion, findsNothing);
    await _show(tester, service, _home(9));
    expect(find.textContaining('17:45 前收尾'), findsOneWidget);
    await _inspect(tester, service, ['2026-11-05', '18:00', '15 分钟', '提交']);
    await tester.enterText(find.byType(TextField), '只发修改后的问题');
    await tester.tap(find.byTooltip('发送'));
    await tester.pumpAndSettle();
    expect(service.created, 1);
    expect(service.prompts, ['只发修改后的问题']);
  });

  testWidgets('日程从更多菜单核对当前日期，返回不创建对话、不改日程', (tester) async {
    final backend = MemoryAgenda();
    final agenda = await opened(backend);
    await addItem(agenda, '私密事项', AgendaKind.event);
    final writes = backend.writes;
    final service = _Service();
    await _show(
      tester,
      service,
      AgendaView(
        service: agenda,
        scopeKey: 1,
        route: ConnectionMode.direct,
        term: 'synthetic',
        display: AgendaDisplayOptions(now: DateTime(2026, 11, 5, 9)),
        onOpenSchool: (_) {},
      ),
    );
    await tester.tap(find.byTooltip('更多日程操作'));
    await tester.pumpAndSettle();
    await _inspect(tester, service, [
      '2026-11-05',
      '冲突',
    ], button: find.textContaining('核对11月5日安排'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(AgendaView), findsOneWidget);
    expect(backend.writes, writes);
    expect(service.prompts, isEmpty);
    expect(service.created, 0);
  });

  testWidgets('全部作业只统计当前课程待交项，已交课程不显示建议', (tester) async {
    final service = _Service();
    await _show(
      tester,
      service,
      CourseHubAssignmentsPage(
        snapshot: CourseHubSnapshot(
          allAssignments: [
            for (final name in ['甲', '乙', '丙'])
              CourseHubAssignment(
                feature: FeatureId.spoc,
                courseName: name,
                detail: FeatureDetail(
                  title: '私密作业',
                  presentation: SpocAssignmentPresentation(
                    courseId: name,
                    courseName: name,
                    assignmentId: name,
                    dueTime: '2099-03-05 18:00:00',
                    status: name == '丙'
                        ? AssignmentSubmissionStatus.submitted
                        : AssignmentSubmissionStatus.unsubmitted,
                    statusText: name == '丙' ? '已交' : '未交',
                  ),
                ),
              ),
          ],
        ),
        onOpenAssignment: (_) {},
      ),
    );
    expect(find.textContaining('2 项待交'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, '丙'));
    await tester.pumpAndSettle();
    expect(_suggestion, findsNothing);
    await tester.tap(find.widgetWithText(ChoiceChip, '乙'));
    await tester.pumpAndSettle();
    await _inspect(tester, service, ['1 项', '2099-03-05', '18:00']);
  });

  testWidgets('单份作业详情不带入正文，已截止时不建议提交', (tester) async {
    final service = _Service();
    Widget item(String due) => AssignmentContent(
      details: [
        FeatureDetail(
          title: '私密标题',
          presentation: SpocAssignmentPresentation(
            courseId: 'id',
            courseName: '私密课程',
            assignmentId: 'id',
            isDetail: true,
            dueTime: due,
            contentPlainText: '私密正文',
            status: AssignmentSubmissionStatus.unsubmitted,
            statusText: '未交',
          ),
        ),
      ],
    );
    await _show(tester, service, item('2000-03-05 19:00:00'));
    expect(_suggestion, findsNothing);
    await _show(tester, service, item('2099-03-05 19:00:00'));
    await _inspect(tester, service, ['19:00', '提交']);
  });

  testWidgets('课表按首节上课时间询问出发安排，未排时间不猜测', (tester) async {
    final service = _Service();
    Widget week(int? day) => ScheduleContent(
      details: [
        FeatureDetail(
          title: '私密课程',
          presentation: ScheduleCoursePresentation(
            courseCode: 'id',
            dayOfWeek: day,
            beginSection: 3,
            endSection: 4,
          ),
        ),
      ],
    );
    await _show(tester, service, week(null));
    expect(_suggestion, findsNothing);
    await _show(tester, service, week(4));
    expect(find.textContaining('09:40 到教室'), findsOneWidget);
    await _inspect(tester, service, ['周四', '09:50', '出发']);
  });

  testWidgets('考试只提示最近考试日的转场，不传科目和座位', (tester) async {
    final service = _Service();
    await _show(
      tester,
      service,
      ExamTimeline(
        details: [
          for (final date in ['2099-03-06', '2099-03-05', '2099-03-05'])
            FeatureDetail(
              title: '私密科目',
              presentation: ExamPresentation(
                arranged: true,
                date: date,
                seat: '私密座位',
              ),
            ),
        ],
      ),
    );
    await _inspect(tester, service, ['2099-03-05', '2 场', '转场']);
  });

  testWidgets('课表多门重叠只提示一次，采用相交节次', (tester) async {
    final service = _Service();
    await _show(
      tester,
      service,
      ScheduleContent(
        details: [
          for (final begin in [1, 2, 3])
            FeatureDetail(
              title: '私密课程',
              presentation: ScheduleCoursePresentation(
                courseCode: '$begin',
                dayOfWeek: 2,
                beginSection: begin,
                endSection: begin + 1,
              ),
            ),
        ],
      ),
    );
    await _inspect(tester, service, ['周二', '第 2 节', '重叠']);
  });

  testWidgets('当天剩余节次不足 45 分钟，不建议查询连续自习', (tester) async {
    await withClock(Clock.fixed(DateTime.utc(2099, 3, 5, 14)), () async {
      await _show(tester, _Service(), _rooms(2));
      expect(_suggestion, findsNothing);
    });
  });

  testWidgets('空教室只沿用匹配结果的校区和日期，无服务时不展示', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await _show(tester, _Service()..configured = false, _rooms(2));
    expect(_suggestion, findsNothing);
    final service = _Service();
    await _show(tester, service, _rooms(1));
    expect(_suggestion, findsNothing);
    await _show(tester, service, _rooms(2));
    await _inspect(tester, service, ['2099-03-05', '沙河', '自习']);
  });
}
