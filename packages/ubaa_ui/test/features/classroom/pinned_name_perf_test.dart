import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/classroom/content.dart';

void main() {
  testWidgets('空教室横向滚动固定教室列使用 Transform.translate 而非 Positioned 重排', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: const TextScaler.linear(2.0)),
          child: child!,
        ),
        home: const Scaffold(
          body: ClassroomContent(
            details: [
              FeatureDetail(
                title: 'A101',
                presentation: ClassroomPresentation(
                  roomId: '1',
                  floorId: 'F1',
                  floorName: '一楼',
                  availableSections: '1,2,3',
                  queryDate: '2026-09-09',
                  campus: 1,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final pinnedFinder = find.ancestor(
      of: find.text('A101'),
      matching: find.byType(Positioned),
    );
    expect(tester.widget<Positioned>(pinnedFinder).left, 0);

    final horizontal = find.byType(SingleChildScrollView).last;
    expect(
      tester
          .widget<SingleChildScrollView>(horizontal)
          .controller!
          .position
          .maxScrollExtent,
      greaterThan(0),
    );
    await tester.drag(horizontal, const Offset(-80, 0));
    await tester.pump();
    expect(
      tester.widget<SingleChildScrollView>(horizontal).controller!.offset,
      greaterThan(0),
    );

    expect(tester.widget<Positioned>(pinnedFinder).left, 0);
    expect(
      find.ancestor(of: find.text('A101'), matching: find.byType(Transform)),
      findsWidgets,
    );
  });
}
