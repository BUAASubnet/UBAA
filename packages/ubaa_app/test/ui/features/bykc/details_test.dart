import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/bykc/display.dart'
    show BykcInfoLine, uiMatchesBykcFilters;
import 'package:ubaa_app/src/ui/features/bykc/page.dart' show BykcTab;
import 'package:ubaa_app/ubaa_app.dart'
    show
        BykcChosenDetailKey,
        BykcCourseDetailKey,
        BykcCoursesKey,
        CoreSlotId,
        ResourceStore;
import 'package:ubaa_app/ui.dart' show UiDestination;
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/home_shell_harness.dart';
import '../../support/write_harness.dart';

void main() {
  testWidgets('详情缺人数时不沿用列表，选课按钮遵循 Core 资格', (tester) async {
    for (final (count, eligibility, route, enabled) in [
      (3, ActionEligibility.allowed, ConnectionMode.direct, true),
      (10, ActionEligibility.allowed, ConnectionMode.direct, true),
      (3, ActionEligibility.unknown, ConnectionMode.direct, false),
      (10, ActionEligibility.allowed, ConnectionMode.webVpn, true),
    ]) {
      final state = await _mount(tester);
      state.catalog = [
        BykcCourseCatalogItem(
          course: BykcCourse(
            id: 71,
            courseName: '合成列表人数',
            status: BykcCourseStatus.available,
            selected: false,
            courseCurrentCount: count,
            courseMaxCount: 10,
            selectEligibility: ActionEligibility.allowed,
            deselectEligibility: ActionEligibility.denied,
          ),
          audienceCampuses: const <String>[],
          hasSignPoints: false,
        ),
      ];
      state.detailRoute = route;
      state.full = (_) => BykcCourseFullDetail(
        course: BykcCourseCatalogItem(
          course: BykcCourse(
            id: 71,
            courseName: '合成空人数详情',
            status: BykcCourseStatus.available,
            selected: false,
            courseMaxCount: 10,
            selectEligibility: eligibility,
            deselectEligibility: ActionEligibility.denied,
          ),
          audienceCampuses: const <String>[],
          hasSignPoints: false,
        ),
        audienceColleges: const <String>[],
        audienceTerms: const <String>[],
        audienceGroups: const <String>[],
      );
      await openFeature(tester, FeatureId.bykc);
      await tester.tap(find.widgetWithText(Card, '合成列表人数'));
      await tester.pumpAndSettle();
      expect(find.text('已报名'), findsNothing);
      expect(
        find.descendant(
          of: find.widgetWithText(Card, '合成空人数详情'),
          matching: find.text('人数已满'),
        ),
        findsNothing,
      );
      await _show(tester, find.text('选课'));
      final button = tester.widget<OutlinedButton>(
        find.widgetWithText(OutlinedButton, '选课'),
      );
      expect(button.onPressed != null, enabled);
      if (enabled) {
        await tester.tap(find.widgetWithText(OutlinedButton, '选课'));
        await tester.pumpAndSettle();
        expect(state.preparedCourses, [(WriteOperation.bykcSelectCourse, 71)]);
      }
      if (count == 10 && route == ConnectionMode.direct) {
        await tester.tap(find.byTooltip('刷新当前查询'));
        await tester.pumpAndSettle();
        await _show(tester, find.text('选课'));
        expect(
          tester
              .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '选课'))
              .onPressed,
          isNotNull,
        );
      }
    }
  });

  for (final (listCount, detailCount) in [(10, 3), (3, 10)]) {
    testWidgets('名单人数由 $listCount 变为 $detailCount 时标签跟随详情', (tester) async {
      final state = await _mount(tester);
      state.catalog = [
        BykcCourseCatalogItem(
          course: BykcCourse(
            id: 71,
            courseName: '合成列表课程',
            status: BykcCourseStatus.available,
            selected: false,
            courseCurrentCount: listCount,
            courseMaxCount: 10,
            selectEligibility: ActionEligibility.unknown,
            deselectEligibility: ActionEligibility.unknown,
          ),
          audienceCampuses: const <String>[],
          hasSignPoints: false,
        ),
      ];
      state.full = (_) => BykcCourseFullDetail(
        course: BykcCourseCatalogItem(
          course: BykcCourse(
            id: 71,
            courseName: '合成详情课程',
            status: BykcCourseStatus.available,
            selected: false,
            courseCurrentCount: detailCount,
            courseMaxCount: 10,
            selectEligibility: ActionEligibility.unknown,
            deselectEligibility: ActionEligibility.unknown,
          ),
          audienceCampuses: const <String>[],
          hasSignPoints: false,
        ),
        audienceColleges: const <String>[],
        audienceTerms: const <String>[],
        audienceGroups: const <String>[],
      );
      await openFeature(tester, FeatureId.bykc);
      final pending = state.pendingFull = Completer<void>();
      late bool showedListCount, showedListFull;
      try {
        await tester.tap(find.widgetWithText(Card, '合成列表课程'));
        await tester.pump();
        showedListCount = _bykcCount(listCount).evaluate().isNotEmpty;
        showedListFull = find.text('人数已满').evaluate().isNotEmpty;
      } finally {
        pending.complete();
      }
      await tester.pumpAndSettle();
      final detailHeading = find.widgetWithText(Card, '合成详情课程');
      expect(
        find.descendant(of: detailHeading, matching: find.text('人数已满')),
        detailCount == 10 ? findsOneWidget : findsNothing,
      );
      expect(_bykcCount(detailCount), findsOneWidget);
      expect(showedListCount, isTrue);
      expect(showedListFull, listCount == 10);
    });
  }

  test('博雅状态、类别和校区取交集，各维度内取并集', () {
    final filters = BykcCourseFilters(
      statuses: [BykcCourseStatus.available, BykcCourseStatus.full],
      categories: [
        BykcCourseSubCategory.aesthetic.displayName,
        BykcCourseSubCategory.moral.displayName,
      ],
      campuses: ['沙河校区', '学院路校区'],
    );
    for (final (status, category, campuses, visible) in [
      (
        BykcCourseStatus.available,
        BykcCourseSubCategory.aesthetic,
        ['沙河校区'],
        true,
      ),
      (
        BykcCourseStatus.available,
        BykcCourseSubCategory.moral,
        ['杭州校区', '学院路校区'],
        true,
      ),
      (BykcCourseStatus.full, BykcCourseSubCategory.aesthetic, ['沙河校区'], true),
      (
        BykcCourseStatus.ended,
        BykcCourseSubCategory.aesthetic,
        ['沙河校区'],
        false,
      ),
      (
        BykcCourseStatus.available,
        BykcCourseSubCategory.unknown,
        ['沙河校区'],
        false,
      ),
      (
        BykcCourseStatus.available,
        BykcCourseSubCategory.aesthetic,
        ['杭州校区'],
        false,
      ),
    ]) {
      final item = BykcCourseCatalogItem(
        course: BykcCourse(
          id: 1,
          courseName: '合成课程',
          status: status,
          selectEligibility: ActionEligibility.unknown,
          deselectEligibility: ActionEligibility.unknown,
        ),
        subCategory: category,
        audienceCampuses: campuses,
        hasSignPoints: false,
      );
      expect(
        uiMatchesBykcFilters(
          item,
          filters.statuses,
          filters.categories,
          filters.campuses,
        ),
        visible,
        reason: '$status、$category、$campuses',
      );
    }
  });

  testWidgets('博雅筛选联动，详情往返与刷新保留筛选，恢复默认清除条件', (tester) async {
    final state = await _mount(tester);
    await openFeature(tester, FeatureId.bykc);
    final readsBeforeFilter = state.catalogReads;
    await openQueryPanel(tester);
    for (final category in BykcCourseSubCategory.values) {
      expect(
        find.widgetWithText(FilterChip, category.displayName),
        category == BykcCourseSubCategory.unknown
            ? findsNothing
            : findsOneWidget,
      );
    }
    await _chip(tester, '美育');
    await _chip(tester, '沙河校区');
    await closeQueryPanel(tester);
    expect(find.widgetWithText(Card, '合成美育沙河'), findsOneWidget);
    expect(find.widgetWithText(Card, '合成德育沙河'), findsNothing);
    expect(find.widgetWithText(Card, '合成美育学院路'), findsNothing);
    expect(state.catalogReads, readsBeforeFilter);
    await tester.tap(find.widgetWithText(Card, '合成美育沙河'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(Card, '合成美育沙河'), findsOneWidget);
    expect(find.widgetWithText(Card, '合成德育沙河'), findsNothing);
    expect(find.widgetWithText(Card, '合成美育学院路'), findsNothing);
    state.catalog = [
      _catalog(73, '刷新学院路', BykcCourseSubCategory.aesthetic, ['学院路校区']),
    ];
    await tester.tap(find.byTooltip('刷新当前查询'));
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的课程'), findsOneWidget);
    await openQueryPanel(tester);
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, '美育')).selected,
      isTrue,
    );
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, '沙河校区'))
          .selected,
      isTrue,
    );
    await tester.ensureVisible(find.widgetWithText(TextButton, '恢复默认'));
    await tester.tap(find.widgetWithText(TextButton, '恢复默认'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, '美育')).selected,
      isFalse,
    );
    expect(find.widgetWithText(FilterChip, '沙河校区'), findsNothing);
    await closeQueryPanel(tester);
    expect(find.widgetWithText(Card, '刷新学院路'), findsOneWidget);
  });

  testWidgets('博雅已选类别校区在切账号后清除', (tester) async {
    final state = await _mount(tester);
    await openFeature(tester, FeatureId.bykc);
    await openQueryPanel(tester);
    await _chip(tester, '美育');
    await _chip(tester, '沙河校区');
    await closeQueryPanel(tester);
    state.update(() => state.username = 'synthetic-b');
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.bykc);
    await openQueryPanel(tester);
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, '美育')).selected,
      isFalse,
    );
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, '沙河校区'))
          .selected,
      isFalse,
    );
  });

  testWidgets('普通详情展示完整字段且上课路径必须经过独立已选读取', (tester) async {
    final state = await _mount(tester);
    await openFeature(tester, FeatureId.bykc);
    await tester.tap(find.widgetWithText(Card, '合成美育沙河'));
    await tester.pumpAndSettle();
    expect(find.text('合成联系人'), findsOneWidget);
    expect(find.text('000-TEST-01'), findsOneWidget);
    expect(find.text('合成开课单位'), findsOneWidget);
    await _show(tester, find.text('适用范围'));
    expect(find.text('合成学院'), findsOneWidget);
    expect(find.text('合成年级'), findsOneWidget);
    expect(find.text('合成人群'), findsOneWidget);
    await _show(tester, find.text('查看上课与下课'));
    expect(find.text('博雅上课'), findsNothing);
    await tester.tap(find.widgetWithText(OutlinedButton, '查看上课与下课'));
    await tester.pumpAndSettle();
    expect(state.chosenReads, greaterThan(0));
    await tester.tap(find.widgetWithText(Card, '合成已选记录'));
    await tester.pumpAndSettle();
    await _show(tester, find.text('博雅上课'));
    expect(
      tester
          .widget<OutlinedButton>(find.widgetWithText(OutlinedButton, '博雅上课'))
          .onPressed,
      isNotNull,
    );
    await tester.tap(find.widgetWithText(OutlinedButton, '博雅上课'));
    await tester.pumpAndSettle();
    expect(state.prepared.single.courseId, 71);
    expect(state.prepared.single.kind, BykcSignKind.signIn);
  });

  testWidgets('已选完整详情保留具体记录考勤并在父刷新失配或重复后清除动作', (tester) async {
    for (final duplicate in [false, true]) {
      final state = await _mount(tester);
      await _openChosen(tester);
      await tester.tap(find.widgetWithText(Card, '合成已选记录'));
      await tester.pumpAndSettle();
      expect(state.chosenDetailReads, contains(71));
      expect(find.text('7002'), findsNothing);
      expect(find.text('合成联系人'), findsOneWidget);
      await _show(tester, find.text('上课信息'));
      expect(find.text('已上课、未下课'), findsOneWidget);
      expect(find.text('考勤通过'), findsNothing);
      state.chosen = duplicate ? [_chosen, _chosen] : const [];
      await tester.tap(find.byTooltip('刷新当前查询'));
      await tester.pumpAndSettle();
      expect(find.text('博雅上课'), findsNothing);
      expect(find.text('退选'), findsNothing);
      await state.store.refreshCoreSlot(
        CoreSlotId.bykcChosen,
        userInitiated: false,
        forceRefresh: true,
      );
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.text('博雅上课'), findsNothing);
    }
  });

  testWidgets('完整详情补查失败明确显示失败并禁止复用旧记录动作', (tester) async {
    final state = await _mount(tester);
    state.failFull = true;
    await _openChosen(tester);
    await tester.tap(find.widgetWithText(Card, '合成已选记录'));
    await tester.pumpAndSettle();
    expect(find.textContaining('合成完整详情读取失败'), findsWidgets);
    expect(find.text('博雅上课'), findsNothing);
    expect(find.text('退选'), findsNothing);
  });

  testWidgets('返回和切账号后迟到详情不能复活旧子帧及筛选', (tester) async {
    final state = await _mount(tester);
    await _openChosen(tester);
    final pending = state.pendingFull = Completer<void>();
    await tester.tap(find.widgetWithText(Card, '合成已选记录'));
    await tester.pump();
    expect(state.chosenDetailReads, contains(71));
    await tester.binding.handlePopRoute();
    await tester.pump();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('合成联系人'), findsNothing);
    expect(find.text('博雅上课'), findsNothing);
    state.update(() => state.username = 'synthetic-b');
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.bykc);
    await openQueryPanel(tester);
    expect(
      tester.widget<FilterChip>(find.widgetWithText(FilterChip, '美育')).selected,
      isFalse,
    );
  });

  testWidgets('普通完整详情刷新失效后不能用旧动作掩盖失败', (tester) async {
    final state = await _mount(tester);
    await openFeature(tester, FeatureId.bykc);
    await tester.tap(find.widgetWithText(Card, '合成美育沙河'));
    await tester.pumpAndSettle();
    state.failFullError = const UiError(
      code: UbaaErrorCode.authenticationRequired,
      title: '会话失效',
      message: '合成会话失效',
    );
    await tester.tap(find.byTooltip('刷新当前查询'));
    await tester.pumpAndSettle();
    final deselect = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, '退选'),
    );
    final signEntry = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, '查看上课与下课'),
    );
    expect(deselect.onPressed, isNull);
    expect(signEntry.onPressed, isNull);
    expect(find.textContaining('合成会话失效'), findsWidgets);
    expect(find.text('合成联系人'), findsOneWidget);
  });

  testWidgets('首页博雅待办进入同一完整详情读取', (tester) async {
    final state = await _mount(tester, home: true);
    final todo = find.text('合成已选记录');
    await _show(tester, todo);
    await tester.tap(todo);
    await tester.pumpAndSettle();
    expect(state.courseDetailReads, contains(71));
    expect(find.text('合成联系人'), findsOneWidget);
  });
}

Finder _bykcCount(int count) => find.byWidgetPredicate(
  (widget) =>
      widget is BykcInfoLine &&
      widget.label == '已报名' &&
      widget.value == '$count',
);

Future<void> _chip(WidgetTester tester, String name) async {
  final chip = find.widgetWithText(FilterChip, name);
  await tester.ensureVisible(chip);
  await tester.tap(chip);
  await tester.pumpAndSettle();
}

Future<void> _show(WidgetTester tester, Finder finder) async {
  if (finder.hitTestable().evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      finder,
      300,
      scrollable: find.byType(Scrollable).hitTestable().last,
      maxScrolls: 30,
    );
  }
  await tester.pumpAndSettle();
}

Future<void> _openChosen(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(Card, FeatureId.bykc.title));
  await tester.pumpAndSettle();
  await tester.tap(
    find.descendant(
      of: find.byType(SegmentedButton<BykcTab>),
      matching: find.text('已选'),
    ),
  );
  await tester.pumpAndSettle();
}

BykcCourseCatalogItem _catalog(
  int id,
  String name,
  BykcCourseSubCategory sub,
  List<String> campuses,
) => BykcCourseCatalogItem(
  course: BykcCourse(
    id: id,
    courseName: name,
    status: BykcCourseStatus.available,
    selected: true,
    selectEligibility: ActionEligibility.denied,
    deselectEligibility: ActionEligibility.allowed,
  ),
  category: BykcCourseCategory.boya,
  subCategory: sub,
  audienceCampuses: campuses,
  hasSignPoints: false,
);

const _chosen = BykcChosenCourse(
  id: 7002,
  courseId: 71,
  courseName: '合成已选记录',
  courseStartDate: '2999-01-01 08:00:00',
  courseEndDate: '2999-01-01 10:00:00',
  checkin: 5,
  pass: 0,
  signEligibility: ActionEligibility.allowed,
  signOutEligibility: ActionEligibility.unknown,
  deselectEligibility: ActionEligibility.allowed,
  signConfig: BykcSignConfig(
    signPoints: <BykcSignPoint>[
      BykcSignPoint(lat: 40.0, lng: 116.3, radius: 50),
    ],
  ),
);

BykcCourseFullDetail _full(int id) => BykcCourseFullDetail(
  course: BykcCourseCatalogItem(
    course: BykcCourse(
      id: id,
      courseName: '合成详情课程',
      status: BykcCourseStatus.selected,
      selected: true,
      selectEligibility: ActionEligibility.denied,
      deselectEligibility: ActionEligibility.allowed,
    ),
    audienceCampuses: const ['沙河校区'],
    hasSignPoints: true,
  ),
  courseContact: '合成联系人',
  courseContactMobile: '000-TEST-01',
  organizerCollegeName: '合成开课单位',
  descriptionPlainText: '第一行\n\n第二行',
  audienceColleges: const ['合成学院'],
  audienceTerms: const ['合成年级'],
  audienceGroups: const ['合成人群'],
  signConfig: const BykcSignConfig(
    signStartDate: '2026-09-16T08:00:00',
    signPoints: <BykcSignPoint>[
      BykcSignPoint(lat: 40.0, lng: 116.3, radius: 50),
      BykcSignPoint(lat: 40.1, lng: 116.4, radius: 50),
    ],
  ),
  attendance: const BykcCourseAttendanceDisplay(
    recordId: 7001,
    courseId: 71,
    checkin: 1,
    pass: 1,
  ),
);

class _Scenario {
  late StateSetter update;
  late ResourceStore store;
  int catalogReads = 0, chosenReads = 0;
  final courseDetailReads = <int>[];
  final chosenDetailReads = <int>[];
  final prepared = <BykcSignAction>[];
  final preparedCourses = <(WriteOperation, int)>[];
  BykcCourseFullDetail Function(int) full = _full;
  String username = 'synthetic-a';
  ConnectionMode detailRoute = ConnectionMode.direct;
  bool failFull = false;
  UiError? failFullError;
  Completer<void>? pendingFull;
  List<BykcCourseCatalogItem> catalog = [
    _catalog(71, '合成美育沙河', BykcCourseSubCategory.aesthetic, ['沙河校区']),
    _catalog(72, '合成德育沙河', BykcCourseSubCategory.moral, ['沙河校区']),
    _catalog(73, '合成美育学院路', BykcCourseSubCategory.aesthetic, ['学院路校区']),
    _catalog(74, '合成未知类别', BykcCourseSubCategory.unknown, []),
  ];
  List<BykcChosenCourse> chosen = [_chosen];
}

Future<_Scenario> _mount(WidgetTester tester, {bool home = false}) async {
  await tester.pumpWidget(const SizedBox());
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(980, 1080);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final state = _Scenario();
  final client = FakeBridgeSessionClient()
    ..onFetchCoreSlot = (id, _, _) async {
      if (id == CoreSlotId.bykcChosen) {
        state.chosenReads++;
        return ReadResult<List<BykcChosenCourse>>(
          resolvedRoute: ConnectionMode.direct,
          data: state.chosen,
        );
      }
      return null;
    }
    ..onFetchDynamicSlot = (key, _, _) async {
      switch (key) {
        case BykcCoursesKey():
          state.catalogReads++;
          return ReadResult<BykcCourseCatalogPage>(
            resolvedRoute: ConnectionMode.direct,
            pagination: PageInfo(
              page: 1,
              size: 20,
              total: state.catalog.length,
              totalPages: 1,
            ),
            data: BykcCourseCatalogPage(
              complete: true,
              content: state.catalog,
              totalElements: state.catalog.length,
              totalPages: 1,
              size: 20,
              number: 1,
            ),
          );
        case BykcCourseDetailKey(:final courseId):
          state.courseDetailReads.add(courseId);
          if (state.pendingFull case final pending?) {
            state.pendingFull = null;
            await pending.future;
          }
          if (state.failFullError case final error?) throw error;
          if (state.failFull) {
            throw const UiError(
              code: UbaaErrorCode.upstreamChanged,
              title: '详情读取失败',
              message: '合成完整详情读取失败',
              retryable: true,
            );
          }
          return ReadResult<BykcCourseFullDetail>(
            resolvedRoute: state.detailRoute,
            data: state.full(courseId),
          );
        case BykcChosenDetailKey(:final courseId):
          state.chosenDetailReads.add(courseId);
          if (state.pendingFull case final pending?) {
            state.pendingFull = null;
            await pending.future;
          }
          if (state.failFull) {
            throw const UiError(
              code: UbaaErrorCode.upstreamChanged,
              title: '详情读取失败',
              message: '合成完整详情读取失败',
              retryable: true,
            );
          }
          final matches = state.chosen
              .where((item) => item.courseId == courseId)
              .toList();
          if (matches.length != 1) {
            return const ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
              resolvedRoute: ConnectionMode.direct,
              data: (null, null),
            );
          }
          return ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
            resolvedRoute: state.detailRoute,
            data: (matches.single, state.full(courseId)),
          );
        default:
          return null;
      }
    };
  final store = ResourceStore(client: client);
  state.store = store;
  addTearDown(store.dispose);
  if (home) {
    store.bykcChosen.seed(
      ReadResult<List<BykcChosenCourse>>(
        resolvedRoute: ConnectionMode.direct,
        data: state.chosen,
      ),
      updatedAt: DateTime(2026, 9, 15),
    );
  }
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.macOS),
      home: StatefulBuilder(
        builder: (context, update) {
          state.update = update;
          return coordinatedShell(
            initialDestination: home ? UiDestination.home : UiDestination.study,
            user: UserSummary(username: state.username),
            store: store,
            snapshots: resolvedHomeSnapshots(),
            onRefresh: () async {},
            onRetryFeature: (_) async {},
            onBykcCourseAction: (operation, id) async {
              state.preparedCourses.add((operation, id));
              throw StateError('仅观察操作入口');
            },
            onBykcSign: (action) async {
              state.prepared.add(action);
              throw StateError('仅观察操作入口');
            },
            onLogout: () async {},
            onLogoutAndClearAccount: () async {},
          );
        },
      ),
    ),
  );
  await tester.pumpAndSettle();
  return state;
}
