import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import '../flow_test.dart' show app, opened;
import '../support.dart';
import 'view_support.dart';

Future<void> openExportAndConfirm(
  WidgetTester tester, {
  bool toggleDeadlines = false,
  bool toggleCompleted = false,
}) async {
  await selectAgendaMenu(tester, '导出日历');
  if (toggleDeadlines) {
    await tester.tap(
      find.byKey(const ValueKey('agenda-export-deadlines-as-events')),
    );
    await tester.pumpAndSettle();
  }
  if (toggleCompleted) {
    await tester.tap(
      find.byKey(const ValueKey('agenda-export-include-completed')),
    );
    await tester.pumpAndSettle();
  }
  await tester.tap(find.byKey(const ValueKey('agenda-export-confirm')));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('导出默认开启截止转日程事件以兼容外部日历，并支持切换选项与日期范围', (tester) async {
    final backend = MemoryAgenda();
    final service = await opened(backend);
    String? savedName;
    await tester.pumpWidget(
      app(
        service,
        saveFile: (value, name, current) async {
          expect(current(), isTrue);
          savedName = name;
          return AgendaFileResult.saved;
        },
      ),
    );
    await tester.pumpAndSettle();

    await openExportAndConfirm(tester);
    expect(savedName, 'UBAA-2026-11-05-2026-12-12.ics');
    expect(backend.exportedCompleted, isFalse);
    expect(backend.exportedDeadlinesAsEvents, isTrue);
    expect(backend.lastQuery?.includeHidden, isFalse);
    expect(backend.lastQuery?.from, '2026-11-05');
    expect(backend.lastQuery?.to, '2026-12-13');
    expect(find.text('日历文件已保存 · 1 项'), findsOneWidget);

    await selectAgendaMenu(tester, '导出日历');
    await tester.tap(find.byKey(const ValueKey('agenda-export-date-range')));
    await tester.pumpAndSettle();
    expect(find.byType(DateRangePickerDialog), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('agenda-export-deadlines-as-events')),
    );
    await tester.tap(
      find.byKey(const ValueKey('agenda-export-include-completed')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('agenda-export-confirm')));
    await tester.pumpAndSettle();
    expect(backend.exportedCompleted, isTrue);
    expect(backend.exportedDeadlinesAsEvents, isFalse);
  });

  testWidgets('缺少学期时明确本机范围并继续交付文件', (tester) async {
    final backend = MemoryAgenda();
    final service = await opened(backend);
    var saved = false;
    await tester.pumpWidget(
      app(
        service,
        term: '',
        saveFile: (value, name, current) async {
          saved = current();
          return AgendaFileResult.saved;
        },
      ),
    );
    await tester.pumpAndSettle();
    await selectAgendaMenu(tester, '导出日历');
    expect(find.text('还没有学期信息，只导出所选日期内你添加的日程。'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('agenda-export-confirm')));
    await tester.pumpAndSettle();
    expect(saved, isTrue);
    expect(backend.lastQuery!.term, isEmpty);
  });

  testWidgets('范围快照交给文件能力，取消与权限错误分别反馈', (tester) async {
    final backend = MemoryAgenda();
    final service = await opened(backend);
    var calls = 0, denied = false;
    Future<AgendaFileResult> save(
      AgendaExportResult value,
      String name,
      bool Function() current,
    ) async {
      expect(current(), isTrue);
      expect(name, endsWith('.ics'));
      expect(value.exportedCount, 1);
      calls++;
      if (denied) throw StateError('合成权限拒绝');
      return AgendaFileResult.cancelled;
    }

    await tester.pumpWidget(app(service, saveFile: save));
    await tester.pumpAndSettle();
    await openExportAndConfirm(tester, toggleCompleted: true);
    expect(calls, 1);
    expect(backend.exportedCompleted, isTrue);
    expect(backend.lastQuery?.route, ConnectionMode.direct);
    expect(find.text('已取消保存'), findsOneWidget);
    denied = true;
    await openExportAndConfirm(tester, toggleCompleted: true);
    expect(calls, 2);
    expect(find.text('保存失败，请检查存储权限后重试'), findsOneWidget);
  });

  testWidgets('系统保存能力不可用时，日历文件提示平台限制', (tester) async {
    final service = await opened(MemoryAgenda());
    await tester.pumpWidget(
      app(
        service,
        saveFile: (_, _, _) async => throw const UiError(
          code: UbaaErrorCode.unsupported,
          title: '暂不支持',
          message: '此功能暂不支持',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openExportAndConfirm(tester);
    expect(find.text('当前平台暂不能保存日历文件'), findsOneWidget);
  });

  testWidgets('旧作用域的导出结果不能打开保存面板，导出面板随作用域关闭', (tester) async {
    final backend = MemoryAgenda()..exportGate = Completer();
    final service = await opened(backend);
    var calls = 0;
    Future<AgendaFileResult> save(
      AgendaExportResult value,
      String name,
      bool Function() current,
    ) async {
      calls++;
      return AgendaFileResult.saved;
    }

    await tester.pumpWidget(app(service, saveFile: save));
    await tester.pumpAndSettle();
    await openExportAndConfirm(tester);
    await tester.pumpWidget(app(service, scope: 2, saveFile: save));
    backend.exportGate!.complete(
      const AgendaExportResult(
        ics: 'synthetic',
        exportedCount: 1,
        skippedUnknownTimeCount: 0,
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, 0);
    await selectAgendaMenu(tester, '导出日历');
    expect(find.byKey(const ValueKey('agenda-export-confirm')), findsOneWidget);
    await tester.pumpWidget(app(service, scope: 3, saveFile: save));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('agenda-export-confirm')), findsNothing);
  });
}
