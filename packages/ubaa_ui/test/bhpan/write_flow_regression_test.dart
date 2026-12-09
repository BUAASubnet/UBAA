import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/bhpan/write_flow.dart';
import 'package:ubaa_ui/src/features/course_hub/course_format.dart';

void main() {
  testWidgets('P0-3: 云盘上传确认弹窗在 name 为空时回退显示 source.name 且不误称免传', (
    tester,
  ) async {
    final generation = ValueNotifier<int>(0);
    addTearDown(generation.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () {
                runBhpanWriteFlow(
                  context: context,
                  request: const BhpanMutation(
                    BhpanMutationKind.uploadFast,
                    target: 'parent-handle',
                    source: BhpanLocalFile(
                      path: '/tmp/report.pdf',
                      name: '实验报告.pdf',
                    ),
                  ),
                  generation: generation,
                  execute: (_) async => const ActionResult(
                    operation: WriteOperation.bhpan,
                    success: true,
                    message: '已上传',
                  ),
                  isCurrent: () => true,
                );
              },
              child: const Text('触发上传'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('触发上传'));
    await tester.pumpAndSettle();

    expect(find.text('上传「实验报告.pdf」'), findsOneWidget);
    expect(find.textContaining('优先尝试云端秒传'), findsOneWidget);
    expect(find.text('上传「」'), findsNothing);
    expect(find.text('秒传「」'), findsNothing);
  });

  testWidgets('P0-6: CourseHub 作业来源失败时如实展示失败提示与重试按钮', (tester) async {
    var retried = 0;
    const hub = CourseHubSnapshot(
      sources: <CourseHubSource, CourseHubSourceStatus>{
        CourseHubSource.spocAssignments: CourseHubSourceStatus(
          CourseHubSourceState.failed,
        ),
        CourseHubSource.judgeAssignments: CourseHubSourceStatus(
          CourseHubSourceState.loading,
        ),
      },
    );
    final notices = courseHubAssignmentNotices(hub, const [
      (CourseHubSource.spocAssignments, 'SPOC 作业'),
      (CourseHubSource.judgeAssignments, '希冀作业'),
    ]);
    expect(notices.incomplete, <String>['SPOC 作业']);
    expect(notices.loading, <String>['希冀作业']);

    final builders = courseHubNoticeRows(
      notices,
      onRetry: () async {
        retried++;
      },
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              for (final builder in builders) Builder(builder: builder),
            ],
          ),
        ),
      ),
    );

    expect(find.textContaining('SPOC 作业加载失败'), findsOneWidget);
    expect(find.textContaining('正在更新希冀作业'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(retried, 1);
  });
}
