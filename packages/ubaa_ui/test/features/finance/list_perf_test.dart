import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/features/finance/view.dart';

class _LargeFinanceService implements FinanceService {
  _LargeFinanceService(this.entries);
  final List<FinanceIncome> entries;

  @override
  Future<FinanceSnapshot?> cached() async => null;

  @override
  Future<FinanceSnapshot> refresh() async => FinanceSnapshot(
    entries: entries,
    total: entries.length,
    route: ConnectionMode.direct,
    fetchedAt: DateTime.utc(2026, 11, 8, 14, 30),
    fromCache: false,
    savedForOffline: true,
  );
}

void main() {
  testWidgets('FinanceView 长列表按视口懒加载月份卡片', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final entries = [
      for (var i = 0; i < 60; i++)
        FinanceIncome(
          id: 'fin-$i',
          project: '项目-$i',
          description: '发放记录-$i',
          amountCents: 10000,
          taxCents: 0,
          paidCents: 10000,
          recordedDate:
              '${2026 - (i ~/ 12)}-${((12 - (i % 12))).toString().padLeft(2, '0')}-15',
          year: '${2026 - (i ~/ 12)}',
          month: '${12 - (i % 12)}',
        ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FinanceView(service: _LargeFinanceService(entries)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('发放记录-0'), findsOneWidget);
    expect(find.text('发放记录-11'), findsNothing);

    final allChip = find.widgetWithText(ChoiceChip, '全部');
    await tester.ensureVisible(allChip);
    await tester.pumpAndSettle();
    await tester.tap(allChip);
    await tester.pumpAndSettle();
    expect(find.text('发放记录-59'), findsNothing);
    expect(
      tester
          .widgetList<SliverList>(find.byType(SliverList))
          .any((sliver) => sliver.delegate is SliverChildBuilderDelegate),
      isTrue,
    );

    final verticalScroll = find
        .descendant(
          of: find.byKey(const PageStorageKey<String>('finance-page')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('发放记录-59'),
      500,
      scrollable: verticalScroll,
    );
    await tester.pumpAndSettle();
    expect(find.text('发放记录-59'), findsOneWidget);
  });
}
