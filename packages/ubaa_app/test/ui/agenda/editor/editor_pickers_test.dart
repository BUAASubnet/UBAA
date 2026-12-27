import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/agenda/editor.dart';
import 'package:ubaa_app/ui.dart';
import '../flow_test.dart' show opened;
import '../support.dart';
import 'pickers_support.dart';

Future<void> openEditor(
  WidgetTester tester,
  AgendaService service, {
  TextScaler textScaler = TextScaler.noScaling,
  ThemeData? theme,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: theme ?? UbaaTheme.light(),
      localizationsDelegates: UbaaTheme.localizationsDelegates,
      supportedLocales: UbaaTheme.supportedLocales,
      locale: UbaaTheme.locale,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: textScaler),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => AgendaEditor(
                  service: service,
                  isCurrent: () => true,
                  now: DateTime(2026, 11, 5, 9),
                  boundary: (child) => child,
                ),
              ),
            ),
            child: const Text('打开编辑器'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开编辑器'));
  await tester.pumpAndSettle();
}

void phone(WidgetTester tester) {
  tester.view.physicalSize = const Size(402, 874);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('日期与时间选择器修改日程并保存校园时区时间', (tester) async {
    phone(tester);
    final backend = MemoryAgenda();
    await openEditor(tester, await opened(backend));
    expect(
      tester.getRect(find.byKey(const ValueKey('agenda-editor-save'))).bottom,
      lessThanOrEqualTo(874),
    );
    await tester.enterText(find.byKey(const ValueKey('agenda-title')), '选择日期');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await setEditorDate(tester, 'start', 6);
    await setEditorDate(tester, 'end', 6);
    await setEditorTime(tester, 'start', 10, 15);
    await setEditorTime(tester, 'end', 11, 45);
    await saveAgendaEditor(tester);
    final content = backend.items.values.single.content;
    expect(content.start?.rfc3339, '2026-11-06T10:15:00+08:00');
    expect(content.end?.rfc3339, '2026-11-06T11:45:00+08:00');
    expect(content.start?.timezone, 'Asia/Shanghai');
  });

  testWidgets('全天日程默认同日可保存，包含式结束日内部加一天且编辑回显减一天', (tester) async {
    phone(tester);
    final backend = MemoryAgenda();
    final service = await opened(backend);
    await openEditor(tester, service);
    await tester.enterText(find.byKey(const ValueKey('agenda-title')), '单日全天');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SwitchListTile, '全天'));
    await tester.pumpAndSettle();
    expect(find.text('结束（次日零点）'), findsNothing);
    expect(find.text('结束'), findsOneWidget);
    // 默认同日直接保存不再报错，内部转为次日零点排他结束。
    await saveAgendaEditor(tester);
    final singleDay = backend.items.values.single.content;
    expect(singleDay.allDay, isTrue);
    expect(singleDay.start?.rfc3339, '2026-11-05T00:00:00+08:00');
    expect(singleDay.end?.rfc3339, '2026-11-06T00:00:00+08:00');

    // 多日全天：结束选 6 日表示包含 5–6 日两天，内部保存为 7 日零点。
    await tester.tap(find.text('打开编辑器'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('agenda-title')), '两日全天');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SwitchListTile, '全天'));
    await tester.pumpAndSettle();
    await setEditorDate(tester, 'end', 6);
    await saveAgendaEditor(tester);
    final multiDayItem = backend.items.values.firstWhere(
      (item) => item.content.title == '两日全天',
    );
    expect(multiDayItem.content.start?.rfc3339, '2026-11-05T00:00:00+08:00');
    expect(multiDayItem.content.end?.rfc3339, '2026-11-07T00:00:00+08:00');

    // 重新编辑时回显包含式结束日期（11月6日）。
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        localizationsDelegates: UbaaTheme.localizationsDelegates,
        supportedLocales: UbaaTheme.supportedLocales,
        locale: UbaaTheme.locale,
        home: AgendaEditor(
          service: service,
          isCurrent: () => true,
          item: multiDayItem,
          now: DateTime(2026, 11, 5, 9),
          boundary: (child) => child,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('agenda-end-date')),
        matching: find.textContaining('11月6日'),
      ),
      findsOneWidget,
    );
    // 开始日期晚于结束日期时自动顺延结束日期。
    await setEditorDate(tester, 'start', 8);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('agenda-end-date')),
        matching: find.textContaining('11月8日'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('无日期待办保存时不附加截止时间', (tester) async {
    phone(tester);
    final backend = MemoryAgenda();
    await openEditor(tester, await opened(backend));
    await tester.tap(find.text('待办'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SwitchListTile, '无日期待办'));
    await tester.enterText(find.byKey(const ValueKey('agenda-title')), '无日期待办');
    await saveAgendaEditor(tester);
    final content = backend.items.values.single.content;
    expect(content.kind, AgendaKind.task);
    expect(content.due, isNull);
  });

  testWidgets('日期待办通过选择器保存截止时间', (tester) async {
    phone(tester);
    final backend = MemoryAgenda();
    await openEditor(tester, await opened(backend));
    await tester.tap(find.text('待办'));
    await tester.pumpAndSettle();
    await setEditorDate(tester, 'due', 7);
    await setEditorTime(tester, 'due', 16, 30);
    await tester.enterText(find.byKey(const ValueKey('agenda-title')), '日期待办');
    await saveAgendaEditor(tester);
    expect(
      backend.items.values.single.content.due?.rfc3339,
      '2026-11-07T16:30:00+08:00',
    );
  });

  testWidgets('按教学周输入非法数字时展示中文提示而非底层异常文案', (tester) async {
    phone(tester);
    final backend = MemoryAgenda();
    await openEditor(tester, await opened(backend));
    await tester.enterText(find.byKey(const ValueKey('agenda-title')), '教学周测试');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();

    final repeatField = find.widgetWithText(
      DropdownButtonFormField<String>,
      '重复',
    );
    await tester.scrollUntilVisible(
      repeatField,
      200,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey('agenda-editor-list')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.tap(repeatField);
    await tester.pumpAndSettle();
    await tester.tap(find.text('按教学周').last);
    await tester.pumpAndSettle();

    final firstWeek = find.byKey(const ValueKey('agenda-first'));
    await tester.scrollUntilVisible(
      firstWeek,
      200,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey('agenda-editor-list')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.enterText(firstWeek, 'abc');
    await saveAgendaEditor(tester);

    expect(backend.items, isEmpty);
    expect(find.text('请输入有效的教学周数字'), findsWidgets);
    expect(find.textContaining('Invalid radix-10'), findsNothing);
  });
}
