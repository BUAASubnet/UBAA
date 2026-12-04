import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import 'package:ubaa_ui/src/features/agenda/detail_content.dart';
import 'package:ubaa_ui/src/features/agenda/editor.dart';
import 'package:ubaa_ui/src/features/agenda/list_content.dart';
import 'package:ubaa_ui/src/features/agenda/view.dart';
import 'package:ubaa_ui/src/features/course_hub/entries.dart';
import '../flow_test.dart' show opened;
import '../support.dart';
import 'pickers_support.dart';

CourseHubCourse _course(String key, String name) => CourseHubCourse(
  key: key,
  name: name,
  courseCode: null,
  credit: null,
  teachers: const [],
  slots: const [],
  nextClass: null,
  spocCourses: const [],
  judgeLinks: const [],
  assignments: const [],
  exams: const [],
  grades: const [],
);

Widget _harness(Widget child) => MaterialApp(
  theme: UbaaTheme.light(),
  localizationsDelegates: UbaaTheme.localizationsDelegates,
  supportedLocales: UbaaTheme.supportedLocales,
  locale: UbaaTheme.locale,
  home: Scaffold(body: child),
);

Future<void> _selectCourse(WidgetTester tester, String name) async {
  final target = find.byKey(const ValueKey('agenda-editor-course'));
  await tester.scrollUntilVisible(
    target,
    200,
    scrollable: find
        .descendant(
          of: find.byKey(const ValueKey('agenda-editor-list')),
          matching: find.byType(Scrollable),
        )
        .first,
  );
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
  await tester.tap(find.text(name).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('AgendaEditor 创建关联课程的待办并在历史课程缺失时兜底回显', (tester) async {
    final backend = MemoryAgenda();
    final service = await opened(backend);
    final hub = ValueNotifier<CourseHubSnapshot>(
      CourseHubSnapshot(
        termCode: '20261',
        courses: [_course('c-os', '操作系统'), _course('c-db', '数据库系统')],
      ),
    );
    addTearDown(hub.dispose);

    await tester.pumpWidget(
      _harness(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => Scaffold(
                  body: AgendaEditor(
                    service: service,
                    isCurrent: () => true,
                    now: DateTime(2026, 11, 5, 9),
                    boundary: (child) => child,
                    courseHub: hub,
                  ),
                ),
              ),
            ),
            child: const Text('打开编辑'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开编辑'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('待办'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('agenda-title')), '完成实验三');
    await _selectCourse(tester, '操作系统');

    await saveAgendaEditor(tester);
    final saved = backend.items.values.single;
    expect(saved.content.kind, AgendaKind.task);
    expect(saved.content.courseKey, 'c-os');
    expect(saved.content.courseName, '操作系统');

    // 当 courseHub 不包含该历史课程时，编辑态仍保留其显示且不报错。
    hub.value = CourseHubSnapshot(
      termCode: '20262',
      courses: [_course('c-db', '数据库系统')],
    );
    await tester.pumpWidget(
      _harness(
        AgendaEditor(
          key: const ValueKey('edit-historical'),
          service: service,
          isCurrent: () => true,
          item: saved,
          now: DateTime(2026, 11, 5, 9),
          boundary: (child) => child,
          courseHub: hub,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('操作系统'), findsOneWidget);
  });

  testWidgets('AgendaEntryTile 与 AgendaDetailContent 展示关联课程并支持进入课程', (
    tester,
  ) async {
    final due = AgendaTime(
      rfc3339: '2026-11-05T10:00:00+08:00',
      timezone: 'Asia/Shanghai',
    );
    final entry = AgendaEntry(
      local: AgendaOccurrence(
        itemId: 'item-1',
        recurrenceId: '2026-11-05T10:00:00+08:00',
        content: AgendaContent(
          kind: AgendaKind.task,
          title: '提交作业一',
          location: '线上',
          courseKey: 'c-net',
          courseName: '计算机网络',
          allDay: false,
          due: due,
        ),
        overridden: false,
      ),
      timing: AgendaTiming(kind: AgendaTimingKind.deadline, due: due),
      sortTime: due,
      soon: false,
      completed: false,
      hidden: false,
    );
    var jumped = 0;

    await tester.pumpWidget(
      _harness(
        Column(
          children: [
            AgendaEntryTile(entry: entry, onOpen: () {}, onComplete: (_) {}),
            Expanded(
              child: AgendaDetailContent(
                entry: entry,
                conflicts: const [],
                onClose: () {},
                onEdit: () {},
                onDelete: () {},
                onComplete: () {},
                onSaveNote: (_) {},
                onHide: () {},
                onOpenSchool: () {},
                onOpenCourse: () => jumped++,
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('计算机网络 · 线上'), findsOneWidget);
    expect(find.text('计算机网络'), findsOneWidget);
    await tester.tap(find.text('进入课程'));
    await tester.pumpAndSettle();
    expect(jumped, 1);
  });

  testWidgets('AgendaView 新建关联课程待办并从详情页跳转至对应课程', (tester) async {
    final backend = MemoryAgenda();
    final service = await opened(backend);
    final hub = ValueNotifier<CourseHubSnapshot>(
      CourseHubSnapshot(
        termCode: '20261',
        courses: [_course('c-algo', '算法设计与分析')],
      ),
    );
    addTearDown(hub.dispose);
    var loaded = 0;
    String? openedKey;

    await tester.pumpWidget(
      _harness(
        CourseHubEntries.wrap(
          hub,
          '20261',
          AgendaView(
            service: service,
            scopeKey: 1,
            route: ConnectionMode.direct,
            term: '20261',
            display: AgendaDisplayOptions(now: DateTime(2026, 11, 5, 9)),
            onOpenSchool: (_) {},
          ),
          (key) => openedKey = key,
          ensureLoaded: () => loaded++,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('新建事项'));
    await tester.pumpAndSettle();
    expect(loaded, 1);

    await tester.tap(find.text('待办'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('agenda-title')),
      '复习动态规划',
    );
    await _selectCourse(tester, '算法设计与分析');
    await saveAgendaEditor(tester);

    expect(find.text('复习动态规划'), findsOneWidget);
    expect(find.textContaining('算法设计与分析'), findsWidgets);

    await tester.tap(find.text('复习动态规划'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('进入课程'));
    await tester.pumpAndSettle();
    expect(openedKey, 'c-algo');
  });
}
