import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/ui/shared/dialogs/sheet.dart' show UiSheetBody;
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

import '../support/home_shell_harness.dart';
import '../support/typed_resources.dart';

const _searchField = ValueKey<String>('resource-search-field');
const _filterButton = ValueKey<String>('resource-filter-button');

Future<FakeBridgeSessionClient> _pumpShell(WidgetTester tester) async {
  final client = FakeBridgeSessionClient();
  final store = fixtureStore(client);
  store.grades.seed(fixtureGrades(['保留的课程结果']), updatedAt: DateTime.now());
  store.exams.seed(fixtureExams, updatedAt: DateTime.now());
  store
      .dynamicSlot<ReadResult<BykcCourseCatalogPage>>(catalogKey)
      .seed(fixtureCatalog('博雅课程示例'), updatedAt: DateTime.now());
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 1000);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: ShellFixture(
        user: const UserSummary(username: 'fixture-student'),
        store: store,
      ).build(),
    ),
  );
  await tester.pumpAndSettle();
  return client;
}

void main() {
  testWidgets('搜索关键字在失焦后仍显示在列表上方，并可一键清除', (tester) async {
    await _pumpShell(tester);
    await openFeature(tester, FeatureId.grades);
    expect(find.text('保留的课程结果'), findsOneWidget);

    await tester.enterText(find.byKey(_searchField), 'zzz');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(find.text('保留的课程结果'), findsNothing);
    expect(
      find.descendant(of: find.byKey(_searchField), matching: find.text('zzz')),
      findsOneWidget,
      reason: '生效中的关键字必须始终可见',
    );

    await tester.tap(find.byTooltip('清除搜索'));
    await tester.pumpAndSettle();
    expect(find.text('保留的课程结果'), findsOneWidget);
    expect(find.byTooltip('清除搜索'), findsNothing);
  });

  testWidgets('考试状态筛选点选即生效，不暴露开发参数或二次确认', (tester) async {
    final queries = await _pumpShell(tester);
    await openFeature(tester, FeatureId.exam);
    await tester.tap(find.byKey(_filterButton));
    await tester.pumpAndSettle();

    for (final text in ['应用筛选', '学期编码', '周次', '筛选详情', '完成']) {
      expect(find.text(text), findsNothing, reason: '筛选面板不应包含“$text”');
    }
    await tester.tap(find.widgetWithText(ChoiceChip, '已安排'));
    await tester.pumpAndSettle();
    expect(queries.fetchedCoreSlots, isEmpty);
    expect(find.text('保留课程 1'), findsOneWidget);
    expect(find.text('待安排课程'), findsNothing);
    expect(
      find.descendant(of: find.byKey(_filterButton), matching: find.text('1')),
      findsOneWidget,
      reason: '筛选按钮显示生效条件数量',
    );
  });

  testWidgets('进入即提供搜索，博雅列表筛选不含视图切换和课程 ID', (tester) async {
    await _pumpShell(tester);
    await tester.tap(
      find
          .byType(NavigationDestination)
          .at(UiDestination.forFeature(FeatureId.bykc).index),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Card, FeatureId.bykc.title));
    await tester.pumpAndSettle();
    expect(find.byKey(_searchField), findsOneWidget);
    await tester.tap(find.byKey(_filterButton));
    await tester.pumpAndSettle();
    for (final text in ['课程 ID', '课程列表', '课程详情', '应用筛选', '完成']) {
      expect(find.text(text), findsNothing, reason: '筛选面板不应包含“$text”');
    }
    await tester.tap(find.widgetWithText(FilterChip, '已过期'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, '已过期'))
          .selected,
      isTrue,
    );
  });

  testWidgets('筛选入口通过统一模态面板打开，返回键只关弹层不退出功能页', (tester) async {
    await _pumpShell(tester);
    await tester.tap(
      find
          .byType(NavigationDestination)
          .at(UiDestination.forFeature(FeatureId.bykc).index),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Card, FeatureId.bykc.title));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(_filterButton));
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(UiSheetBody), findsOneWidget);
    expect(find.byKey(_searchField), findsOneWidget);

    await Navigator.of(tester.element(find.byType(UiSheetBody))).maybePop();
    await tester.pumpAndSettle();

    expect(find.byType(UiSheetBody), findsNothing);
    expect(find.byKey(_filterButton), findsOneWidget);
  });
}
