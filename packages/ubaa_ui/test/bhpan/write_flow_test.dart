import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/bhpan/write_flow.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

void main() {
  testWidgets('未在发起界面确认时弹出确认框，确认后直接执行写入', (tester) async {
    final generation = ValueNotifier(0);
    addTearDown(generation.dispose);
    var executed = false;
    const request = BhpanMutation(BhpanMutationKind.upload, target: 'root');
    const result = ActionResult(
      operation: WriteOperation.bhpan,
      success: true,
      message: '已完成',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () async {
                await runBhpanWriteFlow(
                  context: context,
                  request: request,
                  generation: generation,
                  execute: (_) async {
                    executed = true;
                    return result;
                  },
                  isCurrent: () => true,
                  style: const BhpanWriteStyle(confirmed: false),
                );
              },
              child: const Text('提交'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('提交'));
    await tester.pumpAndSettle();
    expect(find.text('上传文件'), findsOneWidget);
    expect(executed, isFalse);
    await tester.tap(find.widgetWithText(FilledButton, '上传'));
    await tester.pumpAndSettle();
    expect(executed, isTrue);
  });
}
