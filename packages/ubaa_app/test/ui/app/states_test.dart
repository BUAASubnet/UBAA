import 'package:ubaa_app/src/ui/features/coursework/assignment_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/bykc/page.dart' show BykcTab;
import 'package:ubaa_app/src/ui/features/cgyy/page.dart' show CgyyTab;
import 'package:ubaa_app/ubaa_app.dart'
    show
        BykcChosenDetailKey,
        BykcCoursesKey,
        CgyyOrdersKey,
        CoreSlotId,
        ResourceStore;
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_app/src/ui/common/feature_detail.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';
import '../support/write_harness.dart';
import 'package:ubaa_test_support/navigation.dart';

ResourceStore _bykcStore(List<BykcCourseCatalogItem> items) {
  final client = FakeBridgeSessionClient()
    ..remoteDynamicData[const BykcCoursesKey(
      page: 1,
      size: 20,
      all: true,
    )] = ReadResult<BykcCourseCatalogPage>(
      resolvedRoute: ConnectionMode.direct,
      pagination: PageInfo(
        page: 1,
        size: 20,
        total: items.length,
        totalPages: 1,
      ),
      data: BykcCourseCatalogPage(
        complete: true,
        content: items,
        totalElements: items.length,
        totalPages: 1,
        size: 20,
        number: 1,
      ),
    );
  return ResourceStore(client: client);
}

Future<int> fixturePumpBykcError(WidgetTester tester, Object error) async {
  var writeCompletedCalls = 0;
  final store = _bykcStore(const [
    BykcCourseCatalogItem(
      course: BykcCourse(
        id: 42,
        courseName: '课程',
        status: BykcCourseStatus.available,
        selected: false,
        selectEligibility: ActionEligibility.allowed,
        deselectEligibility: ActionEligibility.denied,
      ),
      audienceCampuses: <String>[],
      hasSignPoints: false,
    ),
  ]);
  addTearDown(store.dispose);
  final snapshots = <FeatureId, FeatureSnapshot>{
    for (final feature in FeatureId.values)
      feature: FeatureSnapshot(
        feature: feature,
        status: FeatureLoadStatus.success,
        summary: '已加载',
      ),
  };
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: coordinatedShell(
        user: const UserSummary(username: 'student'),
        store: store,
        snapshots: snapshots,
        onRefresh: () async {},
        onRetryFeature: (_) async {},
        onBykcCourseAction: (_, __) async => throw error,
        onWriteCompleted: (_) async => writeCompletedCalls++,
        onLogout: () async {},
        onLogoutAndClearAccount: () async {},
      ),
    ),
  );
  await openFeature(tester, FeatureId.bykc);
  await tester.pumpAndSettle();
  await tester.tap(find.text('选课').last);
  await tester.pumpAndSettle();
  final confirm = find.widgetWithText(FilledButton, '确认');
  if (confirm.evaluate().isNotEmpty) {
    await tester.tap(confirm);
    await tester.pumpAndSettle();
  }
  return writeCompletedCalls;
}

void _registerBykcStateTests() {
  testWidgets('博雅选课只使用 typed action 且不依赖展示字段名称和值', (tester) async {
    final store = _bykcStore(const [
      BykcCourseCatalogItem(
        course: BykcCourse(
          id: 73,
          courseName: '展示字段已改名的课程',
          status: BykcCourseStatus.available,
          selected: false,
          selectEligibility: ActionEligibility.allowed,
          deselectEligibility: ActionEligibility.denied,
        ),
        audienceCampuses: <String>[],
        hasSignPoints: false,
      ),
    ]);
    addTearDown(store.dispose);
    final snapshots = <FeatureId, FeatureSnapshot>{
      for (final feature in FeatureId.values)
        feature: FeatureSnapshot(
          feature: feature,
          status: FeatureLoadStatus.success,
          summary: '已加载',
        ),
    };
    var prepareCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: store,
          snapshots: snapshots,
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onBykcCourseAction: (operation, courseId) async {
            prepareCalls++;
            expect(operation, WriteOperation.bykcSelectCourse);
            expect(courseId, 73);
            return const ActionResult(
              operation: WriteOperation.bykcSelectCourse,
              success: true,
              message: '已选课',
            );
          },
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await openFeature(tester, FeatureId.bykc);
    await tester.pumpAndSettle();

    final select = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '选课'),
    );
    expect(select.onPressed, isNotNull);
    await tester.tap(find.widgetWithText(FilledButton, '选课'));
    await tester.pumpAndSettle();
    expect(prepareCalls, 1);
  });

  testWidgets('博雅列表里人数已满的课程按钮说明已满且不可点', (tester) async {
    final store = _bykcStore(const [
      BykcCourseCatalogItem(
        course: BykcCourse(
          id: 74,
          courseName: '合成已满课程',
          status: BykcCourseStatus.available,
          selected: false,
          courseCurrentCount: 20,
          courseMaxCount: 20,
          selectEligibility: ActionEligibility.allowed,
          deselectEligibility: ActionEligibility.denied,
        ),
        audienceCampuses: <String>[],
        hasSignPoints: false,
      ),
    ]);
    addTearDown(store.dispose);
    final snapshots = <FeatureId, FeatureSnapshot>{
      for (final feature in FeatureId.values)
        feature: FeatureSnapshot(
          feature: feature,
          status: FeatureLoadStatus.success,
          summary: '已加载',
        ),
    };
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: store,
          snapshots: snapshots,
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onBykcCourseAction: (_, _) async => throw StateError('已满课程不应触发写入回调'),
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await openFeature(tester, FeatureId.bykc);
    await tester.pumpAndSettle();

    expect(find.widgetWithText(OutlinedButton, '选课'), findsNothing);
    final full = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, '已满'),
    );
    expect(full.onPressed, isNull);
  });

  testWidgets('博雅选退课 action 缺失或资格非 allowed 时统一禁用', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = _bykcStore(const [
      BykcCourseCatalogItem(
        course: BykcCourse(
          id: 42,
          courseName: '资格未知',
          status: BykcCourseStatus.available,
          selected: false,
          selectEligibility: ActionEligibility.unknown,
          deselectEligibility: ActionEligibility.unknown,
        ),
        audienceCampuses: <String>[],
        hasSignPoints: false,
      ),
      BykcCourseCatalogItem(
        course: BykcCourse(
          id: 43,
          courseName: '明确拒绝',
          status: BykcCourseStatus.selected,
          selected: true,
          selectEligibility: ActionEligibility.denied,
          deselectEligibility: ActionEligibility.denied,
        ),
        audienceCampuses: <String>[],
        hasSignPoints: false,
      ),
    ]);
    addTearDown(store.dispose);
    var prepareCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: store,
          snapshots: const {},
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onBykcCourseAction: (_, __) async {
            prepareCalls++;
            throw StateError('不可选课程不应触发写入回调');
          },
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await openFeature(tester, FeatureId.bykc);
    await tester.pumpAndSettle();

    final select = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '选课'),
    );
    expect(select.onPressed, isNull);
    final deselect = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, '退选'),
    );
    expect(deselect.onPressed, isNull);
    expect(prepareCalls, 0);
  });

  testWidgets('博雅上课只按 typed action 提交，缺签到点的下课按钮保留但禁用', (tester) async {
    const course = BykcChosenCourse(
      id: 901,
      courseId: 73,
      courseName: '展示字段已改名的已选课程',
      signEligibility: ActionEligibility.allowed,
      signOutEligibility: ActionEligibility.denied,
      deselectEligibility: ActionEligibility.allowed,
      signConfig: BykcSignConfig(
        signPoints: <BykcSignPoint>[
          BykcSignPoint(lat: 40.0, lng: 116.3, radius: 50),
        ],
      ),
    );
    const full = BykcCourseFullDetail(
      course: BykcCourseCatalogItem(
        course: BykcCourse(
          id: 73,
          courseName: '展示字段已改名的已选课程',
          status: BykcCourseStatus.selected,
          selected: true,
          selectEligibility: ActionEligibility.denied,
          deselectEligibility: ActionEligibility.allowed,
        ),
        audienceCampuses: <String>[],
        hasSignPoints: true,
      ),
      audienceColleges: <String>[],
      audienceTerms: <String>[],
      audienceGroups: <String>[],
    );
    final client = FakeBridgeSessionClient()
      ..remoteCoreData[CoreSlotId.bykcChosen] =
          const ReadResult<List<BykcChosenCourse>>(
            resolvedRoute: ConnectionMode.direct,
            data: <BykcChosenCourse>[course],
          )
      ..remoteDynamicData[const BykcChosenDetailKey(
        73,
      )] = const ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
        resolvedRoute: ConnectionMode.direct,
        data: (course, full),
      );
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    final calls = <(int, int, bool)>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: store,
          snapshots: const {},
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onBykcSign: (action) async {
            calls.add((
              action.courseId,
              action.signType,
              action.requiresCoordinates,
            ));
            return const ActionResult(
              operation: WriteOperation.bykcSignCourse,
              success: true,
              message: '已签到',
            );
          },
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await openFeature(tester, FeatureId.bykc);
    await tester.tap(
      find.descendant(
        of: find.byType(SegmentedButton<BykcTab>),
        matching: find.text('已选'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Card, '展示字段已改名的已选课程'));
    await tester.pumpAndSettle();

    final signIn = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, '博雅上课'),
    );
    final signOut = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, '博雅下课'),
    );
    expect(signIn.onPressed, isNotNull);
    expect(signOut.onPressed, isNull);
    await tester.tap(find.text('博雅上课'));
    await tester.pumpAndSettle();
    expect(calls, <(int, int, bool)>[(73, 1, false)]);
    await tester.tap(find.text('博雅下课'));
    await tester.pumpAndSettle();
    expect(calls, <(int, int, bool)>[(73, 1, false)]);
  });

  testWidgets('博雅上课 action 资格 unknown 或 denied 时统一禁用', (tester) async {
    const course = BykcChosenCourse(
      id: 902,
      courseId: 74,
      courseName: '资格未知',
      signEligibility: ActionEligibility.unknown,
      signOutEligibility: ActionEligibility.denied,
      deselectEligibility: ActionEligibility.denied,
      signConfig: BykcSignConfig(
        signPoints: <BykcSignPoint>[
          BykcSignPoint(lat: 40.0, lng: 116.3, radius: 50),
        ],
      ),
    );
    const full = BykcCourseFullDetail(
      course: BykcCourseCatalogItem(
        course: BykcCourse(
          id: 74,
          courseName: '资格未知',
          status: BykcCourseStatus.selected,
          selected: true,
          selectEligibility: ActionEligibility.denied,
          deselectEligibility: ActionEligibility.denied,
        ),
        audienceCampuses: <String>[],
        hasSignPoints: true,
      ),
      audienceColleges: <String>[],
      audienceTerms: <String>[],
      audienceGroups: <String>[],
    );
    final client = FakeBridgeSessionClient()
      ..remoteCoreData[CoreSlotId.bykcChosen] =
          const ReadResult<List<BykcChosenCourse>>(
            resolvedRoute: ConnectionMode.direct,
            data: <BykcChosenCourse>[course],
          )
      ..remoteDynamicData[const BykcChosenDetailKey(
        74,
      )] = const ReadResult<(BykcChosenCourse?, BykcCourseFullDetail?)>(
        resolvedRoute: ConnectionMode.direct,
        data: (course, full),
      );
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    var prepareCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: store,
          snapshots: const {},
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onBykcSign: (_) async {
            prepareCalls++;
            throw StateError('不可上课课程不应触发写入回调');
          },
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await openFeature(tester, FeatureId.bykc);
    await tester.tap(
      find.descendant(
        of: find.byType(SegmentedButton<BykcTab>),
        matching: find.text('已选'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(Card, '资格未知'));
    await tester.pumpAndSettle();

    final signIn = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, '博雅上课'),
    );
    final signOut = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, '博雅下课'),
    );
    expect(signIn.onPressed, isNull);
    expect(signOut.onPressed, isNull);
    expect(prepareCalls, 0);
  });

  testWidgets('普通博雅摘要详情缺失上课 action 时不显示上课入口', (tester) async {
    final store = _bykcStore(const [
      BykcCourseCatalogItem(
        course: BykcCourse(
          id: 42,
          courseName: '普通博雅课程详情',
          status: BykcCourseStatus.available,
          selected: false,
          selectEligibility: ActionEligibility.allowed,
          deselectEligibility: ActionEligibility.denied,
        ),
        audienceCampuses: <String>[],
        hasSignPoints: false,
      ),
    ]);
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: store,
          snapshots: const {},
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onBykcSign: (_) async => throw StateError('普通博雅摘要详情不应提供上课入口'),
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await openFeature(tester, FeatureId.bykc);
    await tester.pumpAndSettle();

    expect(find.text('博雅上课'), findsNothing);
    expect(find.text('博雅下课'), findsNothing);
  });
}

void _registerCgyyStateTest() {
  testWidgets('场馆取消入口只遵守 Core typed 资格和目标一致性', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final client = FakeBridgeSessionClient()
      ..remoteDynamicData[const CgyyOrdersKey()] =
          const ReadResult<CgyyOrdersPage>(
            resolvedRoute: ConnectionMode.direct,
            pagination: PageInfo(page: 1, size: 20, total: 6, totalPages: 1),
            data: CgyyOrdersPage(
              complete: true,
              content: <CgyyOrder>[
                CgyyOrder(
                  id: 18,
                  venueName: '已取消订单',
                  orderStatus: 2,
                  checkStatus: 1,
                  cancelEligibility: ActionEligibility.denied,
                ),
                CgyyOrder(
                  id: 19,
                  venueName: '审批驳回订单',
                  orderStatus: 1,
                  checkStatus: -2,
                  cancelEligibility: ActionEligibility.denied,
                ),
                CgyyOrder(
                  id: 20,
                  venueName: '待审核订单',
                  orderStatus: 1,
                  checkStatus: 2,
                  cancelEligibility: ActionEligibility.allowed,
                  cancelTarget: CgyyCancelOrderTarget(orderId: 20),
                ),
                CgyyOrder(
                  id: 21,
                  venueName: '截止时间已过',
                  orderStatus: 1,
                  checkStatus: 1,
                  cancelEligibility: ActionEligibility.denied,
                ),
                CgyyOrder(
                  id: 22,
                  venueName: '未知状态订单',
                  cancelEligibility: ActionEligibility.unknown,
                ),
                CgyyOrder(
                  id: 23,
                  venueName: '目标不一致订单',
                  orderStatus: 1,
                  checkStatus: 2,
                  cancelEligibility: ActionEligibility.allowed,
                  cancelTarget: CgyyCancelOrderTarget(orderId: 24),
                ),
              ],
              totalElements: 6,
              totalPages: 1,
              size: 20,
              number: 0,
            ),
          );
    final store = ResourceStore(client: client);
    addTearDown(store.dispose);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          store: store,
          snapshots: const {},
          onRefresh: () async {},
          onRetryFeature: (_) async {},
          onCancelCgyy: (_) async {
            fail('状态不可取消的订单不应触发取消回调');
          },
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await tester.tap(find.byIcon(UiDestination.campus.icon));
    await tester.pumpAndSettle();
    await openFeature(tester, FeatureId.cgyy);
    await tester.tap(
      find.descendant(
        of: find.byType(SegmentedButton<CgyyTab>),
        matching: find.text('我的预约'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('取消预约'), findsOneWidget);
  });
}

void _registerSharedStateTests() {
  testWidgets('已有摘要但详情为空的 stale 状态保留摘要并提供重试', (tester) async {
    var retryCalls = 0;
    final snapshots = <FeatureId, FeatureSnapshot>{
      for (final feature in FeatureId.values)
        feature: FeatureSnapshot(
          feature: feature,
          status: feature == FeatureId.schedule
              ? FeatureLoadStatus.stale
              : FeatureLoadStatus.idle,
          summary: feature == FeatureId.schedule ? '旧摘要仍可查看' : null,
          error: feature == FeatureId.schedule
              ? const UiError(
                  code: UbaaErrorCode.networkError,
                  title: '网络暂时不可用',
                  message: '刷新失败，请重试。',
                  retryable: true,
                )
              : null,
          resolvedRoute: feature == FeatureId.schedule
              ? ConnectionMode.direct
              : null,
          details: const <FeatureDetail>[],
        ),
    };
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: coordinatedShell(
          user: const UserSummary(username: 'student'),
          snapshots: snapshots,
          onRefresh: () async {},
          onRetryFeature: (_) async {
            retryCalls++;
          },
          onLogout: () async {},
          onLogoutAndClearAccount: () async {},
        ),
      ),
    );
    await openFeature(tester, FeatureId.schedule);
    await tester.pumpAndSettle();

    expect(find.text('刷新失败，请重试。'), findsOneWidget);
    expect(find.text('旧摘要仍可查看'), findsOneWidget);
    expect(find.text('重试'), findsWidgets);
    await tester.tap(find.text('重试').last);
    await tester.pumpAndSettle();
    expect(retryCalls, 1);
  });

  testWidgets('详情共享加载与空态，十二个领域保留错误、上次详情及重试', (tester) async {
    var retryCalls = 0;
    final features = <(FeatureLoadStatus, Iterable<FeatureId>)>[
      (FeatureLoadStatus.loading, [FeatureId.exam]),
      (
        FeatureLoadStatus.empty,
        [FeatureId.exam, FeatureId.signin, FeatureId.evaluation],
      ),
      (FeatureLoadStatus.failure, FeatureId.values),
      (FeatureLoadStatus.stale, FeatureId.values),
    ];
    for (final (status, ids) in features) {
      for (final feature in ids) {
        final snapshot = FeatureSnapshot(
          feature: feature,
          status: status,
          summary: status == FeatureLoadStatus.stale ? '上次成功摘要' : null,
          details: status == FeatureLoadStatus.stale
              ? <FeatureDetail>[
                  FeatureDetail(
                    title: '上次成功详情',
                    presentation: feature == FeatureId.judge
                        ? JudgeAssignmentPresentation(
                            courseId: 'c',
                            courseName: '合成课程',
                            assignmentId: 'a',
                            status: AssignmentSubmissionStatus.unsubmitted,
                            statusText: '未提交',
                            totalProblems: 1,
                            submittedCount: 0,
                          )
                        : feature == FeatureId.spoc
                        ? const SpocAssignmentPresentation(
                            courseId: 'c',
                            courseName: '合成课程',
                            assignmentId: 'a',
                            status: AssignmentSubmissionStatus.unsubmitted,
                            statusText: '未提交',
                          )
                        : null,
                  ),
                ]
              : const <FeatureDetail>[],
          error:
              status == FeatureLoadStatus.failure ||
                  status == FeatureLoadStatus.stale
              ? const UiError(
                  code: UbaaErrorCode.networkError,
                  title: '读取失败',
                  message: '测试读取失败',
                  retryable: true,
                )
              : null,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: UbaaTheme.light(),
            home: Scaffold(
              body: feature == FeatureId.spoc || feature == FeatureId.judge
                  ? AssignmentDetailView(
                      key: ValueKey((feature, status)),
                      feature: feature,
                      snapshot: snapshot,
                      onBack: () {},
                      onRetry: () async => retryCalls++,
                    )
                  : FeatureDetailView(
                      key: ValueKey((feature, status)),
                      feature: feature,
                      snapshot: snapshot,
                      onBack: () {},
                      onRetry: () async => retryCalls++,
                    ),
            ),
          ),
        );
        switch (status) {
          case FeatureLoadStatus.loading:
            expect(find.bySemanticsLabel('正在加载'), findsWidgets);
          case FeatureLoadStatus.empty:
            expect(
              find.text(switch (feature) {
                FeatureId.signin => '今天没有课程',
                FeatureId.evaluation => '当前没有评教任务',
                _ => '暂无${feature.title}数据',
              }),
              findsOneWidget,
            );
          case FeatureLoadStatus.failure:
            expect(find.text('测试读取失败'), findsOneWidget);
            await tester.tap(find.text('重试').last);
            await tester.pump();
          case FeatureLoadStatus.stale:
            expect(find.text('测试读取失败'), findsOneWidget);
            expect(find.text('上次成功详情'), findsOneWidget);
            await tester.tap(find.text('重试').last);
            await tester.pump();
          case FeatureLoadStatus.idle || FeatureLoadStatus.success:
            fail('状态矩阵不应包含 ${status.name}');
        }
      }
    }
    expect(retryCalls, FeatureId.values.length * 2);
  });

  testWidgets('确定性 typed 提交错误显示安全普通提示而不误报结果不确定', (tester) async {
    final refreshCalls = await fixturePumpBykcError(
      tester,
      const UiError(
        code: UbaaErrorCode.operationConflict,
        title: '操作状态已变化',
        message: '网络或登录状态已变化，请重新操作',
      ),
    );

    expect(find.text('网络或登录状态已变化，请重新操作'), findsOneWidget);
    expect(find.text('结果未确认，请刷新后查看，勿重复提交'), findsNothing);
    expect(refreshCalls, 0);
  });

  testWidgets('typed outcomeUnknown 提交错误只显示固定禁止重试提示', (tester) async {
    final refreshCalls = await fixturePumpBykcError(
      tester,
      const UiError(
        code: UbaaErrorCode.outcomeUnknown,
        title: '结果待核对',
        message: '不应直接展示的自定义文案',
      ),
    );

    expect(find.text('结果未确认，请刷新后查看，勿重复提交'), findsOneWidget);
    expect(find.text('不应直接展示的自定义文案'), findsNothing);
    expect(refreshCalls, 0);
  });

  testWidgets('未知提交异常提示结果不确定且先核对', (tester) async {
    final refreshCalls = await fixturePumpBykcError(
      tester,
      Exception('/private/session?token=secret'),
    );

    expect(find.text('结果未确认，请刷新后查看，勿重复提交'), findsOneWidget);
    expect(find.text('操作失败，请刷新后重试'), findsNothing);
    expect(find.textContaining('secret'), findsNothing);
    expect(refreshCalls, 0);
  });
}

void main() {
  _registerBykcStateTests();
  _registerCgyyStateTest();
  _registerSharedStateTests();
}
