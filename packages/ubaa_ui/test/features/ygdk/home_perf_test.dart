import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/ygdk/home_flow.dart';
import 'package:ubaa_ui/src/features/ygdk/record_card.dart';
import 'package:ubaa_ui/src/write/ygdk/draft.dart';

void main() {
  testWidgets('YgdkHomeFlow 打卡记录长列表按视口懒加载', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final draft = YgdkFormDraft();
    addTearDown(draft.dispose);

    final records = [
      for (var i = 0; i < 100; i++)
        YgdkRecordPresentation(
          recordId: i,
          imageCount: 0,
          isOpen: false,
          itemName: '长跑-$i',
          startTime: '2026-10-01 08:00',
          endTime: '2026-10-01 08:30',
        ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: YgdkHomeFlow(
            snapshot: FeatureSnapshot(
              feature: FeatureId.ygdk,
              status: FeatureLoadStatus.success,
              overview: YgdkOverview(
                termCount: 10,
                classifyId: 31,
                classifyName: '阳光长跑',
                defaultItemId: 1,
                defaultItemName: '长跑',
                termTarget: 16,
                weekCount: 2,
                weekTarget: 3,
                records: YgdkHomeRecords(
                  page: 1,
                  size: 100,
                  total: 100,
                  hasMore: false,
                  content: records,
                ),
              ),
            ),
            formContext: YgdkFormContext(draft: draft),
            query: const FeatureQuery(view: FeatureQueryView.summary),
            cacheEpoch: 0,
            filter: '',
            fallback: const SizedBox(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('长跑-0'), findsOneWidget);
    expect(find.text('长跑-99'), findsNothing);
    expect(find.byType(YgdkRecordCard).evaluate().length, lessThan(30));
    expect(
      tester
          .widgetList<SliverList>(find.byType(SliverList))
          .any((sliver) => sliver.delegate is SliverChildBuilderDelegate),
      isTrue,
    );

    await tester.scrollUntilVisible(find.text('长跑-99'), 600);
    await tester.pumpAndSettle();
    expect(find.text('长跑-99'), findsOneWidget);
  });
}
