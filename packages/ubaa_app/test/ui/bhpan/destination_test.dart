import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/bhpan/dialogs.dart';

import 'support.dart';

void main() {
  for (final switchScope in [false, true]) {
    testWidgets('目录选择器${switchScope ? '作用域更换' : '关闭'}后，迟到的唯一根目录不再触发子目录读取', (
      tester,
    ) async {
      final service = _DelayedRoot();
      final scope = ValueNotifier(0);
      addTearDown(scope.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () =>
                    bhpanDestination(context, service, scope: scope),
                child: const Text('打开选择器'),
              ),
            ),
          ),
        ),
      );

      try {
        await tester.tap(find.text('打开选择器'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        expect(service.reads.map((read) => read.view), [
          BhpanReadView.personalRoot,
        ]);
        if (switchScope) {
          scope.value++;
        } else {
          await tester.tap(find.byTooltip('取消'));
        }
        service.finishRoot.complete();
        await tester.idle();
        expect(find.text('选择目标文件夹'), findsOneWidget);
        expect(service.reads.map((read) => read.view), [
          BhpanReadView.personalRoot,
        ]);
      } finally {
        if (!service.finishRoot.isCompleted) service.finishRoot.complete();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
      }
      expect(find.text('选择目标文件夹'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}

class _DelayedRoot extends Files {
  final finishRoot = Completer<void>();

  @override
  Future<ReadResult<BhpanPage>> read(BhpanRead query) async {
    if (query.view != BhpanReadView.personalRoot) return super.read(query);
    reads.add(query);
    await finishRoot.future.timeout(const Duration(seconds: 5));
    return page([root]);
  }
}
