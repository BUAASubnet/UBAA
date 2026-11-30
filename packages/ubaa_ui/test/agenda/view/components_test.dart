import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/agenda/page/data_sheet.dart';
import 'package:ubaa_ui/src/features/agenda/page/layout.dart';

void main() {
  testWidgets('数据面板转发学校刷新，刷新期间禁用重复触发', (tester) async {
    final data = AgendaQueryResult(entries: [], sources: []);
    var refreshed = 0;
    Future<void> pump({required bool refreshing}) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgendaDataSheet(
            data: data,
            now: AgendaTime(
              rfc3339: '2026-11-05T09:00:00+08:00',
              timezone: 'Asia/Shanghai',
            ),
            available: true,
            schoolRefreshing: refreshing,
            onRefreshSchool: () async {
              refreshed++;
            },
            onImportSchedule: () => fail('刷新学校日程应走专用回调'),
          ),
        ),
      ),
    );
    await pump(refreshing: false);
    await tester.tap(find.widgetWithText(FilledButton, '刷新学校日程'));
    expect(refreshed, 1);

    await pump(refreshing: true);
    final button = find.widgetWithText(FilledButton, '正在刷新');
    expect(tester.widget<FilledButton>(button).onPressed, isNull);
  });

  testWidgets('学校数据提示打开数据面板', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgendaDataNotice(
            data: AgendaQueryResult(entries: [], sources: []),
            onOpen: () => opened++,
          ),
        ),
      ),
    );
    await tester.tap(find.text('学校事项待刷新'));
    expect(opened, 1);
  });

  testWidgets('页面布局保留侧栏与详情宽度，主区左滑切换到下一段', (tester) async {
    final offsets = <int>[];
    var created = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AgendaPageLayout(
            scale: 1,
            toolbar: const Text('标题'),
            header: const Text('日期控制'),
            content: const SizedBox.expand(),
            sidebar: const [Text('月历')],
            detail: const Text('事项详情'),
            onMove: offsets.add,
            onCreate: () => created++,
          ),
        ),
      ),
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('agenda-sidebar'))).width,
      296,
    );
    expect(
      tester.getSize(find.byKey(const ValueKey('agenda-detail-pane'))).width,
      320,
    );
    await tester.fling(
      find.byKey(const ValueKey('agenda-swipe')),
      const Offset(-100, 0),
      800,
    );
    expect(offsets, [1]);
    await tester.tap(find.byTooltip('新建事项'));
    expect(created, 1);
  });
}
