import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import '../flow_test.dart' show app, opened;
import '../editor/actions_test.dart' show saveEditor;
import 'view_modes_test.dart' show course, reveal;
import '../support.dart';
import 'view_support.dart';
import '../editor/pickers_support.dart';

void viewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  testWidgets('搜索中的词语导航不切换日期，导航按钮聚焦后支持键盘切周', (tester) async {
    final backend = MemoryAgenda();
    final actual = await opened(backend);
    await tester.pumpWidget(app(actual));
    await tester.pumpAndSettle();
    final search = await openAgendaSearch(tester);
    await reveal(tester, search);
    await tester.enterText(search, '课程 安排');
    final original = backend.lastQuery!.to;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    expect(backend.lastQuery!.to, original, reason: '编辑搜索文字时保留平台的词语导航');
    FocusManager.instance.primaryFocus?.unfocus();
    final next = find.byTooltip('下一周');
    Focus.of(tester.element(next)).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pumpAndSettle();
    expect(backend.lastQuery!.to, isNot(original));
  });

  testWidgets('宽屏详情栏编辑备注，刷新保留选择，路线变化清除旧详情', (tester) async {
    viewport(tester, const Size(1600, 1000));
    final backend = MemoryAgenda()..school.add(course());
    final service = await opened(backend);
    await tester.pumpWidget(app(service));
    await tester.pumpAndSettle();
    await tester.tap(find.text('合成课程时段'));
    await tester.pumpAndSettle();
    final pane = find.byKey(const ValueKey('agenda-detail-pane'));
    expect(
      find.descendant(of: pane, matching: find.text('已缓存')),
      findsOneWidget,
    );
    await tester.pumpWidget(app(service, projectionKey: 2));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: pane, matching: find.text('已缓存')),
      findsOneWidget,
    );
    await tester.tap(find.text('添加备注…'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, '备注'), '宽屏备注');
    await tester.pump();
    await tester.tap(find.text('保存备注'));
    await tester.pumpAndSettle();
    expect(backend.overlays.values.single.value.note, '宽屏备注');
    // 宽屏非模态详情栏保存备注后保留选中，不清空详情栏。
    expect(
      find.descendant(of: pane, matching: find.text('合成课程时段')),
      findsOneWidget,
    );
    // 三栏模式下新建 FAB 位于中间主栏内，不遮挡右侧详情栏。
    final fabRect = tester.getRect(find.byKey(const ValueKey('agenda-create')));
    final paneRect = tester.getRect(pane);
    expect(fabRect.right, lessThanOrEqualTo(paneRect.left));
    await tester.tap(find.byKey(const ValueKey('agenda-day-2026-11-06')));
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: pane, matching: find.text('选择事项查看详情')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('agenda-day-2026-11-05')));
    await tester.pumpAndSettle();
    backend.gate = Completer();
    await tester.pumpWidget(app(service, scope: 2));
    await tester.pump();
    expect(find.widgetWithText(TextField, '备注'), findsNothing);
    expect(
      find.descendant(of: pane, matching: find.text('选择事项查看详情')),
      findsOneWidget,
    );
    backend.gate!.complete(AgendaQueryResult(entries: [], sources: []));
    await tester.pumpAndSettle();
  });

  testWidgets('路线变化同时撤销冲突提示和旧编辑器，不能继续保存', (tester) async {
    final backend = MemoryAgenda()..school.add(course());
    final service = await opened(backend);
    await tester.pumpWidget(app(service));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('agenda-create')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('agenda-title')), '旧路线安排');
    await setEditorTime(tester, 'start', 10, 0);
    await setEditorTime(tester, 'end', 11, 0);
    await saveEditor(tester);
    expect(find.text('与课程时间冲突'), findsOneWidget);
    await tester.pumpWidget(app(service, scope: 2));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FloatingActionButton>(
            find.byKey(const ValueKey('agenda-create')),
          )
          .onPressed,
      isNotNull,
    );
    expect(backend.writes, 0);
  });

  for (final replaceService in [true, false]) {
    final label = replaceService ? '同账号换服务' : '前台恢复学期';
    testWidgets('$label后，旧冲突查询不报告保存失败，草稿可保存', (tester) async {
      final previous = MemoryAgenda();
      final next = replaceService ? MemoryAgenda() : previous;
      final service = await opened(previous);
      final restored = replaceService ? await opened(next) : service;
      await tester.pumpWidget(app(service));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('agenda-create')));
      await tester.pumpAndSettle();
      final title = find.byKey(const ValueKey('agenda-title'));
      await tester.enterText(title, '恢复后继续编辑的日程');

      final initialQuery = previous.lastQuery;
      final query = Completer<AgendaQueryResult>();
      previous.gate = query;
      try {
        await saveEditor(tester);
        expect(previous.lastQuery, isNot(same(initialQuery)));
        expect(find.text('保存中…'), findsOneWidget);
        if (replaceService) {
          var closed = false;
          Object? closeError;
          unawaited(
            service.close().then<void>(
              (_) {
                closed = true;
              },
              onError: (Object error) {
                closeError = error;
              },
            ),
          );
          await tester.pump();
          if (!closed && closeError == null) {
            await tester.pump(const Duration(seconds: 5));
          }
          expect(closeError, isNull);
          expect(closed, isTrue, reason: '关闭日程服务不能等待在途冲突查询');
          expect(title, findsOneWidget);
        }
        previous.gate = null;
        await tester.pumpWidget(app(restored, term: 'recovered'));
        await tester.pumpAndSettle();
        expect(
          tester.widget<TextFormField>(title).controller!.text,
          '恢复后继续编辑的日程',
        );
        query.completeError(const AgendaException(AgendaFailure.corrupt));
        await tester.pumpAndSettle();
        expect(find.text('保存失败，原事项保持，请重试'), findsNothing);
        expect(find.text('登录状态或网络已变化，请刷新后再试'), findsNothing);
        expect(previous.writes, 0);
        expect(next.writes, 0);
        await saveEditor(tester);
        expect(next.items.values.single.content.title, '恢复后继续编辑的日程');
      } finally {
        if (!query.isCompleted) {
          query.complete(AgendaQueryResult(entries: [], sources: []));
        }
        await tester.pump();
      }
    });
  }

  testWidgets('日程搜索支持匹配地点、自建备注并忽略首尾空格', (tester) async {
    final backend = MemoryAgenda()..school.add(course());
    final service = await opened(backend);
    await service.create(
      AgendaDraft(
        content: AgendaContent(
          kind: AgendaKind.event,
          title: '小组讨论',
          location: '新主楼G849',
          notes: '带上实验报告',
          allDay: false,
          start: AgendaTime(
            rfc3339: '2026-11-05T14:00:00+08:00',
            timezone: 'Asia/Shanghai',
          ),
          end: AgendaTime(
            rfc3339: '2026-11-05T15:00:00+08:00',
            timezone: 'Asia/Shanghai',
          ),
        ),
        exdates: const [],
      ),
      AgendaTime(
        rfc3339: '2026-11-01T09:00:00+08:00',
        timezone: 'Asia/Shanghai',
      ),
    );
    await tester.pumpWidget(app(service));
    await tester.pumpAndSettle();

    final search = await openAgendaSearch(tester);
    await tester.enterText(search, '  新主楼G849  ');
    await tester.pumpAndSettle();
    expect(find.text('小组讨论'), findsOneWidget);
    expect(find.text('合成课程时段'), findsNothing);

    await tester.enterText(search, '实验报告');
    await tester.pumpAndSettle();
    expect(find.text('小组讨论'), findsOneWidget);
  });

  testWidgets('切换账号关闭旧日程草稿，再次新建使用空表单', (tester) async {
    final previous = MemoryAgenda();
    final next = MemoryAgenda();
    final service = await opened(previous);
    final restored = AgendaService(next);
    await restored.openAccount('other');
    await tester.pumpWidget(app(service));
    await tester.pumpAndSettle();
    final create = find.byKey(const ValueKey('agenda-create'));
    final title = find.byKey(const ValueKey('agenda-title'));
    await tester.tap(create);
    await tester.pumpAndSettle();
    await tester.enterText(title, '只属于原账号的草稿');
    await tester.pumpWidget(app(restored));
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    await tester.tap(create);
    await tester.pumpAndSettle();
    expect(tester.widget<TextFormField>(title).controller!.text, isEmpty);
    expect(previous.writes, 0);
    expect(next.writes, 0);
  });
}
