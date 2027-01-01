import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/src/host/coordinators/telemetry_recorder.dart';
import 'package:ubaa_app/ui.dart';

void main() {
  testWidgets('FriendlyErrorCard 透传 feature 并在 scope 晚挂载时仍能补报', (tester) async {
    final shown = <(UiError, String?)>[];
    const err1 = UiError(
      code: UbaaErrorCode.timeout,
      kind: UbaaErrorKind.network,
      retryable: true,
      issueId: 'issue-1',
      title: '请求超时',
      message: '请稍后重试',
    );
    const err2 = UiError(
      code: UbaaErrorCode.networkError,
      kind: UbaaErrorKind.network,
      retryable: true,
      issueId: 'issue-2',
      title: '网络异常',
      message: '请检查网络',
    );

    // 先在没有 UiDiagnosticsScope 的情况下渲染，不应永久吞掉上报。
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: const Scaffold(
          body: FriendlyErrorCard(error: err1, feature: 'grades'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(shown, isEmpty);

    // 随后挂载 UiDiagnosticsScope，应自动补报。
    Widget wrap(UiError error, {String? feature}) => MaterialApp(
      theme: UbaaTheme.light(),
      home: UiDiagnosticsScope(
        onErrorShown: (e, {String? feature}) => shown.add((e, feature)),
        child: Scaffold(
          body: FriendlyErrorCard(error: error, feature: feature),
        ),
      ),
    );
    await tester.pumpWidget(wrap(err1, feature: 'grades'));
    await tester.pumpAndSettle();
    expect(shown, [(err1, 'grades')]);

    // 同一 issueId 与 feature 重建不重复上报。
    await tester.pumpWidget(wrap(err1, feature: 'grades'));
    await tester.pumpAndSettle();
    expect(shown, hasLength(1));

    // 不同 issueId 重新上报。
    await tester.pumpWidget(wrap(err2, feature: 'repair'));
    await tester.pumpAndSettle();
    expect(shown.map((e) => (e.$1.issueId, e.$2)), [
      ('issue-1', 'grades'),
      ('issue-2', 'repair'),
    ]);
  });

  testWidgets('HostTelemetryRecorder 按 issueId 反查 feature 并对重复渲染去重', (
    tester,
  ) async {
    final log = LocalDiagnostics();
    final sink = MockTelemetryClient();
    final recorder = HostTelemetryRecorder(log)..connect(sink);
    final recorded = log.record(
      operation: DiagnosticOperation.repairList,
      error: const UiError(
        code: UbaaErrorCode.networkError,
        kind: UbaaErrorKind.network,
        retryable: true,
        title: '网络异常',
        message: '请检查网络',
      ),
    );

    Widget wrap(Key cardKey) => MaterialApp(
      theme: UbaaTheme.light(),
      home: UiDiagnosticsScope(
        onErrorShown: recorder.uiErrorShown,
        child: Scaffold(
          body: FriendlyErrorCard(key: cardKey, error: recorded),
        ),
      ),
    );

    await tester.pumpWidget(wrap(const ValueKey('first')));
    await tester.pumpAndSettle();
    // 全新卡片实例重建同一 issueId 仍由 HostTelemetryRecorder 去重。
    await tester.pumpWidget(wrap(const ValueKey('second')));
    await tester.pumpAndSettle();

    expect(sink.records, hasLength(1));
    expect(sink.records.single.name, 'ui_error_shown');
    expect(sink.records.single.properties['feature'], 'repair');
  });
}
