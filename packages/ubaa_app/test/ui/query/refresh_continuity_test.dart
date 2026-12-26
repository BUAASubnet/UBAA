import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/navigation.dart';

import '../support/home_shell_harness.dart';
import '../support/typed_resources.dart';

void main() {
  testWidgets('已有内容从待更新到刷新和真实失败，只在失败后提供重试', (tester) async {
    _viewport(tester, const Size(799, 1000));
    final state = _store(stale: true);
    addTearDown(state.dispose);
    await _mount(tester, state);
    await _open(tester, FeatureId.grades);
    expect(find.text('保留课程 0'), findsOneWidget);
    expect(
      find.widgetWithText(TextButton, '重试'),
      findsNothing,
      reason: '没有请求错误时，旧内容不能被判为失败',
    );
    state.grades.value = state.grades.value.copyWith(
      activity: SyncActivity.userRefreshing,
      clearIssue: true,
    );
    await tester.pump();
    expect(find.text('保留课程 0'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '重试'), findsNothing);
    state.grades.value = SlotState(
      data: _grades(),
      stale: true,
      issue: const UiError(
        code: UbaaErrorCode.networkError,
        title: '读取失败',
        message: '合成网络错误',
        retryable: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('合成网络错误'), findsOneWidget);
    expect(find.widgetWithText(TextButton, '重试'), findsOneWidget);
    expect(find.text('保留课程 0'), findsOneWidget);
    state.grades.value = state.grades.value.copyWith(
      activity: SyncActivity.userRefreshing,
      clearIssue: true,
    );
    await tester.pump();
    expect(find.widgetWithText(TextButton, '重试'), findsNothing);
    state.grades.seed(_grades(), updatedAt: DateTime.now());
    await tester.pumpAndSettle();
    expect(find.text('保留课程 0'), findsOneWidget);
  });
  testWidgets('已打开详情切换主题后标题颜色与当前主题一致', (tester) async {
    _viewport(tester, const Size(834, 1210));
    final state = _store();
    addTearDown(state.dispose);
    await _mount(tester, state);
    await _open(tester, FeatureId.grades);
    final shell = tester.state(find.byType(UbaaMainShell));
    await _mount(tester, state, themeMode: ThemeMode.dark);
    expect(tester.state(find.byType(UbaaMainShell)), same(shell));
    final title = find.text('保留课程 0');
    final theme = Theme.of(tester.element(title));
    expect(theme.brightness, Brightness.dark);
    expect(
      tester.widget<Text>(title).style?.color,
      theme.textTheme.titleMedium?.color,
    );
  });

  for (final next in [FeatureLoadStatus.success, FeatureLoadStatus.stale]) {
    testWidgets('详情刷新经过加载后保留本地搜索和滚动：${next.name}', (tester) async {
      _viewport(tester, const Size(799, 1000));
      final state = _store();
      addTearDown(state.dispose);
      await _mount(tester, state);
      await _open(tester, FeatureId.grades);

      await tester.enterText(_search, '保留课程');
      await closeQueryPanel(tester);
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView), const Offset(0, -280));
      await tester.pumpAndSettle();
      final before = _offset(tester);
      expect(before, greaterThan(0));

      state.grades.value = state.grades.value.copyWith(
        activity: SyncActivity.userRefreshing,
      );
      await tester.pump(const Duration(milliseconds: 100));
      state.grades.seed(
        _grades(),
        updatedAt: DateTime.now(),
        stale: next == FeatureLoadStatus.stale,
      );
      await tester.pumpAndSettle();

      expect(searchText(tester), '保留课程');
      expect(_offset(tester), closeTo(before, 1));
      expect(find.text('不匹配的课程'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('明确空结果清除旧条目但再次有结果时保留本地搜索', (tester) async {
    _viewport(tester, const Size(799, 1000));
    final state = _store();
    addTearDown(state.dispose);
    await _mount(tester, state);
    await _open(tester, FeatureId.grades);

    await tester.enterText(_search, '保留课程');
    await closeQueryPanel(tester);
    await tester.pumpAndSettle();
    state.grades.seed(fixtureGrades([]), updatedAt: DateTime.now());
    await tester.pumpAndSettle();
    expect(find.text('保留课程 0'), findsNothing);
    expect(find.text('暂无成绩查询数据'), findsOneWidget);
    state.grades.seed(_grades(), updatedAt: DateTime.now());
    await tester.pumpAndSettle();
    expect(searchText(tester), '保留课程');
    expect(find.text('不匹配的课程'), findsNothing);
  });
}

ReadResult<GradeData> _grades() =>
    fixtureGrades([for (var i = 0; i < 20; i++) '保留课程 $i', '不匹配的课程']);

ResourceStore _store({bool stale = false}) =>
    ResourceStore()
      ..grades.seed(_grades(), updatedAt: DateTime.now(), stale: stale);

void _viewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetViewInsets);
}

Future<void> _mount(
  WidgetTester tester,
  ResourceStore state, {
  double scale = 1,
  UiDestination initialDestination = UiDestination.study,
  ThemeMode themeMode = ThemeMode.light,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      darkTheme: UbaaTheme.dark(),
      themeMode: themeMode,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(scale)),
        child: child!,
      ),
      home: ShellFixture(
        store: state,
        initialDestination: initialDestination,
        onRefresh: () async => fail('本地状态操作不得全量刷新'),
        onRetryFeature: (_) async => fail('本地状态操作不得默认刷新'),
      ).build(),
    ),
  );
  await tester.pumpAndSettle();
}

Finder get _search => searchField;
double _offset(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    )
    .position
    .pixels;

Future<void> _open(WidgetTester tester, FeatureId feature) async {
  await openFeature(tester, feature);
}
