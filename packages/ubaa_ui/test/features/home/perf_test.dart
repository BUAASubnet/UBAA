import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/home/schedule.dart';
import 'package:ubaa_ui/src/features/home/todo_grid.dart';

class _IntrinsicSpy extends SingleChildRenderObjectWidget {
  const _IntrinsicSpy({required this.onIntrinsic, super.child});
  final VoidCallback onIntrinsic;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderIntrinsicSpy(onIntrinsic);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderIntrinsicSpy renderObject,
  ) {
    renderObject.onIntrinsic = onIntrinsic;
  }
}

class _RenderIntrinsicSpy extends RenderProxyBox {
  _RenderIntrinsicSpy(this.onIntrinsic);
  VoidCallback onIntrinsic;

  @override
  double computeMaxIntrinsicHeight(double width) {
    onIntrinsic();
    return super.computeMaxIntrinsicHeight(width);
  }
}

void main() {
  testWidgets('单列 HomeTodoGrid 不调用 getMaxIntrinsicHeight', (tester) async {
    var intrinsicCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            child: HomeTodoGrid(
              children: [
                _IntrinsicSpy(
                  onIntrinsic: () => intrinsicCalls++,
                  child: const SizedBox(height: 80, child: Text('待办1')),
                ),
                _IntrinsicSpy(
                  onIntrinsic: () => intrinsicCalls++,
                  child: const SizedBox(height: 120, child: Text('待办2')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    expect(intrinsicCalls, 0);
    expect(tester.getSize(find.text('待办1').first).height, lessThan(120));
  });

  testWidgets('HomeScheduleSection 已结束课程卡片不使用 Opacity(saveLayer)', (
    tester,
  ) async {
    final now = DateTime(2026, 10, 10, 18, 0);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HomeScheduleSection(
            now: now,
            onOpenSchedule: () {},
            state: HomeScheduleState(
              date: '2026-10-10',
              snapshot: const FeatureSnapshot(
                feature: FeatureId.schedule,
                status: FeatureLoadStatus.success,
                details: [
                  FeatureDetail(
                    title: '高等数学',
                    presentation: TodayCoursePresentation(
                      time: '08:00-09:35',
                      place: '主楼 101',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    expect(
      find.descendant(
        of: find.byType(HomeScheduleSection),
        matching: find.byType(Opacity),
      ),
      findsNothing,
    );
  });
}
