import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ui.dart';

void main() {
  UiIssueAccess buildAccess({
    required bool Function() enabled,
    required void Function(bool) setEnabled,
  }) => UiIssueAccess(
    recent: () async => const [],
    lookup: (_) => null,
    clear: () async {},
    export: (_) async => null,
    share: true,
    markReadback: (_, _, _) {},
    prepareFull: () async => (coverage: 'coverage', send: () async => null),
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
}
