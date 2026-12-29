import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/coursework/signin_qr_button.dart';

final _qr = find.byTooltip('上课二维码');
final _scan = find.widgetWithText(FilledButton, '上课');

void main() {
  testWidgets('提交成功但刷新失败使用警告提示并提供读回错误详情', (tester) async {
    await _mount(
      tester,
      SigninPhase.open,
      onScan: (_) async => const ActionResult(
        operation: WriteOperation.signinCommitScan,
        success: true,
        message: '上课成功',
        issue: UiError(
          code: UbaaErrorCode.timeout,
          title: '超时',
          message: '读取超时',
          issueId: 'UBAA-readback',
        ),
      ),
    );
    await tester.tap(_scan);
    await tester.pumpAndSettle();
    expect(find.textContaining('签到已成功'), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsNothing);
    await tester.tap(find.text('错误详情'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('官网正常？查看技术信息与反馈'));
    await tester.pumpAndSettle();
    expect(find.textContaining('UBAA-readback'), findsOneWidget);
  });
  testWidgets('签到窗口内紧凑并排，二维码和扫码各自触发', (tester) async {
    var opened = 0, scanned = 0;
    await _mount(
      tester,
      SigninPhase.open,
      onOpen: () => opened++,
      onScan: (_) async {
        scanned++;
        return null;
      },
    );

    expect(find.byIcon(Icons.qr_code_2_rounded), findsOneWidget);
    expect(find.bySemanticsLabel('上课二维码'), findsOneWidget);
    expect(tester.getCenter(_qr).dx, lessThan(tester.getCenter(_scan).dx));
    expect(tester.getCenter(_qr).dy, tester.getCenter(_scan).dy);
    expect(tester.getSize(_qr).height, tester.getSize(_scan).height);
    expect(tester.takeException(), isNull);

    await tester.tap(_qr);
    expect(opened, 1);
    expect(scanned, 0);
    await tester.tap(_scan);
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(scanned, 1);
  });

  testWidgets('已签到只保留窗口内的二维码，未开放时只显示禁用上课按钮', (tester) async {
    await _mount(tester, SigninPhase.completedOpen, onOpen: () {});
    expect(find.text('已签到'), findsOneWidget);
    expect(_qr, findsOneWidget);
    expect(_scan, findsNothing);

    await _mount(tester, SigninPhase.upcoming, onOpen: () {});
    expect(_qr, findsNothing);
    expect(tester.widget<FilledButton>(_scan).onPressed, isNull);
    expect(find.byTooltip('上课前 10 分钟开放'), findsOneWidget);
    expect(find.text('上课前 10 分钟开放'), findsNothing);
  });

  testWidgets('扫错课可以取消，继续签到后显示成功，处理中连点只启动一次', (tester) async {
    var scanned = 0, submitted = 0;
    final submit = Completer<ActionResult?>();
    await _mount(
      tester,
      SigninPhase.open,
      onScan: (confirmMismatch) async {
        scanned++;
        if (!await confirmMismatch()) return null;
        submitted++;
        return submit.future;
      },
    );
    await tester.tap(_scan);
    await tester.tap(_scan, warnIfMissed: false);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('另一门课程'), findsOneWidget);
    expect(scanned, 1);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(submitted, 0);

    await tester.tap(_scan);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('仍要签到'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(submitted, 1);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(_scan);
    expect(scanned, 2);
    submit.complete(
      const ActionResult(
        operation: WriteOperation.signinCommitScan,
        success: true,
        message: '签到成功',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('签到成功'), findsOneWidget);
  });
}

Future<void> _mount(
  WidgetTester tester,
  SigninPhase phase, {
  VoidCallback? onOpen,
  Future<ActionResult?> Function(Future<bool> Function())? onScan,
}) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: Center(
        child: SizedBox(
          width: 140,
          child: SigninQrButton(phase: phase, onOpen: onOpen, onScan: onScan),
        ),
      ),
    ),
  ),
);
