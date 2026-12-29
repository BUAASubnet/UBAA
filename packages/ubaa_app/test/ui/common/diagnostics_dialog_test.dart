import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show SystemChannels;
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';

void main() {
  UiIssueAccess buildAccess({
    required bool Function() enabled,
    required void Function(bool) setEnabled,
    UiRecentIssue? Function(String)? lookup,
    String Function(String)? formatSummaryText,
    Future<String?> Function(String)? export,
    Future<UiReportPreview> Function()? prepareFull,
    bool includePrepareFull = true,
  }) => UiIssueAccess(
    recent: () async => const [],
    lookup: lookup ?? (_) => null,
    clear: () async {},
    export: export ?? (_) async => null,
    share: true,
    markReadback: (_, _, _) {},
    formatSummaryText: formatSummaryText,
    prepareFull: includePrepareFull
        ? (prepareFull ??
              () async => (coverage: 'coverage', send: () async => null))
        : null,
    rawCaptureEnabled: enabled,
    setRawCaptureEnabled: setEnabled,
  );

  testWidgets('诊断信息面板展示请求记录开关并可即时切换', (tester) async {
    var enabled = false;
    final calls = <bool>[];
    final access = buildAccess(
      enabled: () => enabled,
      setEnabled: (value) {
        enabled = value;
        calls.add(value);
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: UiDiagnosticsScope(
          issues: access,
          exportReport: (_) async => null,
          child: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => uiShowDiagnosticsDialog(context, () => '{}'),
                child: const Text('打开诊断'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开诊断'));
    await tester.pumpAndSettle();

    final toggleFinder = find.widgetWithText(SwitchListTile, '记录本次运行请求（脱敏）');
    expect(toggleFinder, findsOneWidget);
    expect(find.text('默认开启，仅存于本次运行内存、不落盘；关闭后立即清空记录'), findsOneWidget);
    expect(tester.widget<SwitchListTile>(toggleFinder).value, isFalse);

    await tester.tap(toggleFinder);
    await tester.pumpAndSettle();
    expect(enabled, isTrue);
    expect(calls, [true]);
    expect(tester.widget<SwitchListTile>(toggleFinder).value, isTrue);

    await tester.tap(toggleFinder);
    await tester.pumpAndSettle();
    expect(enabled, isFalse);
    expect(calls, [true, false]);
    expect(tester.widget<SwitchListTile>(toggleFinder).value, isFalse);
  });

  testWidgets('summaryOnly 模式下不展示请求记录开关', (tester) async {
    var enabled = false;
    final access = buildAccess(
      enabled: () => enabled,
      setEnabled: (value) => enabled = value,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: UiDiagnosticsScope(
          issues: access,
          exportReport: (_) async => null,
          child: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => uiShowDiagnosticsDialog(
                  context,
                  () => '{}',
                  summaryOnly: true,
                ),
                child: const Text('打开摘要诊断'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开摘要诊断'));
    await tester.pumpAndSettle();

    expect(find.text('记录本次运行请求（脱敏）'), findsNothing);
  });

  testWidgets('学校上游错误详情默认折叠技术信息与反馈入口，展开后支持复制与导出', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    const error = UiError(
      code: UbaaErrorCode.networkError,
      title: '无法连接学校服务',
      message: '请检查网络或校园网连接后重试',
      issueId: 'UBAA-summary-1',
    );
    const formatted =
        'UBAA 2.3.1 · android\n时间：2026-12-27 03:00:00\n操作：成绩\n错误：network_error\n连接：直连\n编号：UBAA-summary-1';
    final exportedSingle = <String>[];
    var fullPrepared = 0;
    var fullSent = 0;

    final access = buildAccess(
      enabled: () => true,
      setEnabled: (_) {},
      lookup: (id) => id == 'UBAA-summary-1'
          ? (
              error: error,
              operation: '成绩',
              time: DateTime(2026, 12, 27, 3),
              count: 1,
              details: const ['操作：featureRead', '连接：直连'],
            )
          : null,
      formatSummaryText: (id) => formatted,
      export: (id) async {
        exportedSingle.add(id);
        return '已分享单次问题';
      },
      prepareFull: () async {
        fullPrepared++;
        return (
          coverage: '包含 1 条错误摘要和 2 条请求记录。',
          send: () async {
            fullSent++;
            return '完整诊断已导出';
          },
        );
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: UiDiagnosticsScope(
          issues: access,
          child: const Scaffold(body: FriendlyErrorCard(error: error)),
        ),
      ),
    );

    await tester.tap(find.text('错误详情'));
    await tester.pumpAndSettle();

    // 上游错误默认显示归因提示且不突出主分享按钮
    expect(find.text('这通常是学校系统或网络波动导致'), findsOneWidget);
    expect(find.text('分享本次问题'), findsNothing);
    expect(find.text('错误编号：UBAA-summary-1'), findsNothing);

    await tester.tap(find.text('官网正常？查看技术信息与反馈'));
    await tester.pumpAndSettle();

    expect(find.text('错误编号：UBAA-summary-1'), findsOneWidget);
    expect(find.text('复制诊断摘要'), findsOneWidget);
    expect(find.text('复制编号'), findsOneWidget);
    expect(find.text('分享本次问题'), findsOneWidget);
    expect(find.text('导出完整诊断'), findsOneWidget);

    await tester.tap(find.text('复制诊断摘要'));
    await tester.pumpAndSettle();
    expect(copied, [formatted]);
    expect(find.text('诊断摘要已复制'), findsOneWidget);

    await tester.tap(find.text('复制编号'));
    await tester.pumpAndSettle();
    expect(copied, [formatted, 'UBAA-summary-1']);

    await tester.tap(find.text('分享本次问题'));
    await tester.pumpAndSettle();
    expect(exportedSingle, ['UBAA-summary-1']);

    await tester.tap(find.text('导出完整诊断'));
    await tester.pumpAndSettle();
    expect(fullPrepared, 1);
    expect(find.text('确认诊断范围'), findsOneWidget);
    expect(find.text('包含 1 条错误摘要和 2 条请求记录。'), findsOneWidget);
    expect(fullSent, 0);

    await tester.tap(find.text('确认分享'));
    await tester.pumpAndSettle();
    expect(fullSent, 1);
  });

  testWidgets('非上游错误详情直接提供主分享按钮、编号复制与完整诊断', (tester) async {
    final copied = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    const error = UiError(
      code: UbaaErrorCode.parseError,
      kind: UbaaErrorKind.parse,
      title: '数据异常',
      message: '学校返回的数据无法识别',
      issueId: 'UBAA-parse-1',
    );
    const formatted = '错误：parse_error\n编号：UBAA-parse-1';
    final exportedSingle = <String>[];

    final access = buildAccess(
      enabled: () => true,
      setEnabled: (_) {},
      lookup: (id) => id == 'UBAA-parse-1'
          ? (
              error: error,
              operation: '成绩',
              time: DateTime(2026, 12, 27, 3),
              count: 1,
              details: const ['操作：featureRead'],
            )
          : null,
      formatSummaryText: (id) => formatted,
      export: (id) async {
        exportedSingle.add(id);
        return '已分享单次问题';
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: UiDiagnosticsScope(
          issues: access,
          child: const Scaffold(body: FriendlyErrorCard(error: error)),
        ),
      ),
    );

    await tester.tap(find.text('错误详情'));
    await tester.pumpAndSettle();

    expect(find.text('这通常是学校系统或网络波动导致'), findsNothing);
    expect(find.text('错误编号：UBAA-parse-1'), findsOneWidget);
    expect(find.text('复制诊断摘要'), findsOneWidget);
    expect(find.text('分享本次问题'), findsOneWidget);
    expect(find.text('导出完整诊断'), findsOneWidget);

    await tester.tap(find.byTooltip('复制编号'));
    await tester.pumpAndSettle();
    expect(copied, ['UBAA-parse-1']);

    await tester.tap(find.text('分享本次问题'));
    await tester.pumpAndSettle();
    expect(exportedSingle, ['UBAA-parse-1']);
  });

  testWidgets('未提供 prepareFull 时错误详情面板不显示导出完整诊断', (tester) async {
    const error = UiError(
      code: UbaaErrorCode.timeout,
      title: '学校系统响应超时',
      message: '请稍后重试',
      issueId: 'UBAA-no-full-1',
    );
    final access = buildAccess(
      enabled: () => false,
      setEnabled: (_) {},
      includePrepareFull: false,
      lookup: (id) => (
        error: error,
        operation: '课表',
        time: DateTime(2026, 12, 27, 3),
        count: 1,
        details: const ['操作：featureRead'],
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: UiDiagnosticsScope(
          issues: access,
          child: const Scaffold(body: FriendlyErrorCard(error: error)),
        ),
      ),
    );

    await tester.tap(find.text('错误详情'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('官网正常？查看技术信息与反馈'));
    await tester.pumpAndSettle();
    expect(find.text('复制诊断摘要'), findsOneWidget);
    expect(find.text('导出完整诊断'), findsNothing);
  });
}
