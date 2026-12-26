import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/agenda/format.dart' show AgendaAccess;
import 'package:ubaa_app/src/ui/features/bykc/catalog_view.dart';
import 'package:ubaa_app/src/ui/features/bykc/page.dart' show BykcTab;
import 'package:ubaa_app/ubaa_app.dart'
    show
        BykcCourseDetailKey,
        BykcCoursesKey,
        CoreSlotId,
        DynamicResourceKey,
        ResourceStore;
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/home_shell_harness.dart';
import '../../support/write_harness.dart';

Finder actionButton(String label) => find
    .ancestor(
      of: find.descendant(
        of: find.widgetWithText(Card, '合成课程'),
        matching: find.text(label),
      ),
      matching: find.byWidgetPredicate((widget) => widget is ButtonStyleButton),
    )
    .first;

void main() {
  testWidgets('后台续载保留已显示课程的选课入口，整页刷新和写入期间禁用', (tester) async {
    var calls = 0;
    final page2Gate = Completer<void>();
    final client = FakeBridgeSessionClient()
      ..onFetchDynamicSlot = (key, _, _) async {
        if (key is BykcCoursesKey && key.page == 2) {
          await page2Gate.future;
        }
        return _catalogPage(
          page: key is BykcCoursesKey ? key.page : 1,
          total: 2,
          size: 1,
          allowed: true,
        );
      };
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    store
        .dynamicSlot<ReadResult<BykcCourseCatalogPage>>(
          const BykcCoursesKey(page: 1, size: 1, all: true),
        )
        .seed(
          _catalogPage(page: 1, total: 2, size: 1, allowed: true),
          updatedAt: DateTime.now(),
        );

    Future<void> show({required bool writing}) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BykcCatalogView(
            store: store,
            cacheEpoch: 0,
            pageSize: 1,
            writeBusy: writing,
            filters: BykcCourseFilters(),
            onWrite: (operation, id, {refreshAfterWrite}) async {
              expect(operation, WriteOperation.bykcSelectCourse);
              expect(id, 71);
              calls++;
            },
          ),
        ),
      ),
    );
    await show(writing: false);
    await tester.pump();
    expect(
      tester.widget<ButtonStyleButton>(actionButton('选课')).onPressed,
      isNotNull,
    );
    await tester.tap(actionButton('选课'));
    expect(calls, 1);

    await show(writing: true);
    await tester.pump();
    expect(
      tester.widget<ButtonStyleButton>(actionButton('选课')).onPressed,
      isNull,
    );
    await tester.tap(actionButton('选课'));
    expect(calls, 1);

    // 后台续载完成后，整页标脏刷新期间禁用选课
    page2Gate.complete();
    await tester.pumpAndSettle();
    store
        .dynamicSlot<ReadResult<BykcCourseCatalogPage>>(
          const BykcCoursesKey(page: 2, size: 1, all: true),
        )
        .markStale();
    await show(writing: false);
    await tester.pump();
    expect(
      tester.widget<ButtonStyleButton>(actionButton('选课')).onPressed,
      isNull,
    );
  });

  for (final chosen in [false, true]) {
    testWidgets('${chosen ? '已选' : '可选'}列表按钮直接提交一次且不触发卡片导航', (tester) async {
      final gate = Completer<ActionResult>();
      final state = await mount(
        tester,
        chosen: chosen,
        commit: () => gate.future,
      );
      final label = chosen ? '退选' : '选课';
      final button = actionButton(label);
      final before = state.fetches.length;
      await tester.tap(button);
      await tester.pump();
      if (chosen) {
        await tester.pumpAndSettle();
        await tester.tap(find.text('确认退选'));
        await tester.pump();
      }
      await tester.pump(const Duration(milliseconds: 100));
      expect(state.targets, [(state.operation, 71)]);
      expect(state.commits, 1);
      expect(state.fetches.length, before);
      expect(
        tester.widget<ButtonStyleButton>(actionButton('${label}中…')).onPressed,
        isNull,
      );
      await tester.tap(actionButton('${label}中…'));
      await tester.pump();
      expect(state.commits, 1);
      gate.complete(result(state.operation));
      await tester.pumpAndSettle();
      expect(state.fetches.length, greaterThan(before));
      expect(find.widgetWithText(AppBar, FeatureId.bykc.title), findsOneWidget);
      expect(state.commits, 1);
    });
  }

  for (final unknown in [false, true]) {
    testWidgets('列表选课${unknown ? '结果未知只核对一次' : '明确失败不刷新'}且不重复提交', (
      tester,
    ) async {
      final state = await mount(
        tester,
        commit: () async => unknown
            ? throw const UiError(
                code: UbaaErrorCode.outcomeUnknown,
                title: '结果待核对',
                message: '请勿重复提交',
              )
            : result(WriteOperation.bykcSelectCourse, success: false),
      );
      final before = state.fetches.length;
      await tester.tap(actionButton('选课'));
      await tester.pumpAndSettle();
      expect(state.commits, 1);
      expect(state.fetches.length, before + (unknown ? 1 : 0));
      expect(find.widgetWithText(AppBar, FeatureId.bykc.title), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(state.commits, 1);
    });
  }

  testWidgets('列表未知资格禁止选课，点击正文仍能打开详情', (tester) async {
    final state = await mount(
      tester,
      allowed: false,
      commit: () async => result(WriteOperation.bykcSelectCourse),
    );
    expect(
      tester.widget<ButtonStyleButton>(actionButton('选课')).onPressed,
      isNull,
    );
    await tester.tap(find.text('合成课程'));
    await tester.pumpAndSettle();
    expect(
      state.fetches.whereType<BykcCourseDetailKey>().map((k) => k.courseId),
      contains(71),
    );
    expect(state.targets, isEmpty);
    expect(state.commits, 0);
  });
}

ActionResult result(WriteOperation operation, {bool success = true}) =>
    ActionResult(
      operation: operation,
      success: success,
      message: success ? '操作成功' : '操作未完成',
    );

ReadResult<BykcCourseCatalogPage> _catalogPage({
  required int page,
  required int total,
  required int size,
  required bool allowed,
}) => ReadResult<BykcCourseCatalogPage>(
  resolvedRoute: ConnectionMode.direct,
  pagination: PageInfo(
    page: page,
    size: size,
    total: total,
    totalPages: (total / size).ceil(),
    hasMore: page * size < total,
  ),
  data: BykcCourseCatalogPage(
    complete: true,
    content: <BykcCourseCatalogItem>[
      BykcCourseCatalogItem(
        course: BykcCourse(
          id: 71,
          courseName: '合成课程',
          status: BykcCourseStatus.available,
          selected: false,
          courseStartDate: '2026-11-18 14:00:00',
          courseEndDate: '2026-11-18 16:00:00',
          selectEligibility: allowed
              ? ActionEligibility.allowed
              : ActionEligibility.unknown,
          deselectEligibility: ActionEligibility.denied,
        ),
        audienceCampuses: const <String>[],
        hasSignPoints: false,
      ),
    ],
    totalElements: total,
    totalPages: (total / size).ceil(),
    size: size,
    number: page,
  ),
);

class Scenario {
  Scenario(this.chosen, this.allowed);
  final bool chosen, allowed;
  int commits = 0, readbacks = 0;
  final targets = <(WriteOperation, int)>[];
  final fetches = <Object>[];
  WriteOperation get operation => chosen
      ? WriteOperation.bykcDeselectCourse
      : WriteOperation.bykcSelectCourse;
}

Future<Scenario> mount(
  WidgetTester tester, {
  bool chosen = false,
  bool allowed = true,
  AgendaAccess agenda = const AgendaAccess(),
  required Future<ActionResult> Function() commit,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1100, 1200);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  final state = Scenario(chosen, allowed);
  final client = FakeBridgeSessionClient()
    ..onFetchCoreSlot = (id, _, _) async {
      if (id == CoreSlotId.bykcChosen) {
        state.fetches.add(id);
        return ReadResult<List<BykcChosenCourse>>(
          resolvedRoute: ConnectionMode.direct,
          data: <BykcChosenCourse>[
            BykcChosenCourse(
              id: 9001,
              courseId: 71,
              courseName: '合成课程',
              signEligibility: ActionEligibility.denied,
              signOutEligibility: ActionEligibility.denied,
              deselectEligibility: allowed
                  ? ActionEligibility.allowed
                  : ActionEligibility.unknown,
            ),
          ],
        );
      }
      return null;
    }
    ..onFetchDynamicSlot = (DynamicResourceKey key, _, _) async {
      state.fetches.add(key);
      return switch (key) {
        BykcCoursesKey() => _catalogPage(
          page: key.page,
          total: 1,
          size: key.size,
          allowed: allowed,
        ),
        BykcCourseDetailKey(:final courseId) =>
          ReadResult<BykcCourseFullDetail>(
            resolvedRoute: ConnectionMode.direct,
            data: BykcCourseFullDetail(
              course: BykcCourseCatalogItem(
                course: BykcCourse(
                  id: courseId,
                  courseName: '合成课程',
                  status: BykcCourseStatus.available,
                  selected: false,
                  courseStartDate: '2026-11-18 14:00:00',
                  courseEndDate: '2026-11-18 16:00:00',
                  selectEligibility: allowed
                      ? ActionEligibility.allowed
                      : ActionEligibility.unknown,
                  deselectEligibility: ActionEligibility.denied,
                ),
                audienceCampuses: const <String>[],
                hasSignPoints: false,
              ),
              audienceColleges: const <String>[],
              audienceTerms: const <String>[],
              audienceGroups: const <String>[],
            ),
          ),
        _ => null,
      };
    };
  final store = ResourceStore(client: client);
  addTearDown(store.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: coordinatedShell(
        user: const UserSummary(username: 'synthetic'),
        store: store,
        agenda: agenda,
        snapshots: resolvedHomeSnapshots(),
        onRefresh: () async {},
        onRetryFeature: (_) async {},
        onBykcCourseAction: (operation, id) {
          state.targets.add((operation, id));
          state.commits++;
          return commit();
        },
        onWriteCompleted: (_) async {
          state.readbacks++;
        },
        onLogout: () async {},
        onLogoutAndClearAccount: () async {},
      ),
    ),
  );
  await tester.pumpAndSettle();
  await openFeature(tester, FeatureId.bykc);
  if (chosen) {
    await tester.tap(
      find.descendant(
        of: find.byType(SegmentedButton<BykcTab>),
        matching: find.text('已选'),
      ),
    );
    await tester.pumpAndSettle();
  }
  return state;
}
