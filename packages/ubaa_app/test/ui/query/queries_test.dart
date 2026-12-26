import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

import '../support/typed_resources.dart';
import '../support/write_harness.dart';

void main() {
  testWidgets('成绩筛选点选已出成绩即显示派生视图', (tester) async {
    final client = FakeBridgeSessionClient();
    final store = fixtureStore(client);
    store.grades.seed(
      const ReadResult(
        data: GradeData(
          termCode: '20261',
          grades: [
            Grade(courseName: '已有分数', score: '85', credit: 2),
            Grade(courseName: '尚无分数', credit: 2),
          ],
        ),
      ),
      updatedAt: DateTime.now(),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          snapshots: const {},
          store: store,
          onRefresh: () async {},
          onRetryFeature: (_) async => fail('本地筛选不应发起读取'),
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await openFeature(tester, FeatureId.grades);
    expect(find.text('尚无分数'), findsOneWidget);
    await openQueryPanel(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '已出成绩'));
    await tester.pumpAndSettle();
    await closeQueryPanel(tester);
    expect(find.text('已有分数'), findsOneWidget);
    expect(find.text('尚无分数'), findsNothing);
    expect(client.fetchedCoreSlots, isEmpty);
  });
}
