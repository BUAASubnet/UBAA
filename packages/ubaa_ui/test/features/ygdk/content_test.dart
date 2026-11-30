import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/async_pause.dart';
import 'package:ubaa_test_support/recovery.dart' as support;
import 'package:ubaa_ui/src/features/ygdk/home_flow.dart';
import 'package:ubaa_ui/src/write/ygdk/draft.dart';
import 'package:ubaa_ui/ubaa_ui.dart' show UiDestination;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../support/navigation.dart';
import '../../support/write_harness.dart';

void main() {
  testWidgets('在线概览学期次数未知时不显示零次进度', (tester) async {
    await _open(tester, termCount: null, termTarget: 16);
    expect(find.text('本学期认定次数 --'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });
  testWidgets('记录部分空页不冒称没有记录并保留重试', (tester) async {
    await _open(
      tester,
      records: YgdkHomeRecords(
        page: 1,
        size: 20,
        classifyId: 31,
        evidence: DataEvidence(
          accountId: 'synthetic',
          origin: DataOrigin.persisted,
          fetchedAt: DateTime(2026, 9, 20, 9, 30),
          complete: false,
          savedForOffline: true,
        ),
      ),
    );
    expect(find.text('暂无打卡记录'), findsNothing);
    expect(find.text('打卡记录尚未核对完整'), findsNothing);
  });
  testWidgets('分类变化且新记录失败时清除旧分类记录', (tester) async {
    await _open(tester);
    expect(find.text('合成历史运动'), findsOneWidget);
    await _open(
      tester,
      classifyId: 32,
      navigate: false,
      records: const YgdkHomeRecords(
        page: 1,
        size: 20,
        classifyId: 32,
        errorCode: UbaaErrorCode.networkError,
      ),
    );
    expect(find.text('合成历史运动'), findsNothing);
    expect(find.text('打卡记录读取失败'), findsOneWidget);
  });
  testWidgets('首次记录刷新失败仍展示持久缓存中的同分类内容', (tester) async {
    await _open(
      tester,
      records: YgdkHomeRecords(
        page: 1,
        size: 20,
        classifyId: 31,
        content: _records.content,
        errorCode: UbaaErrorCode.networkError,
        evidence: DataEvidence(
          accountId: 'synthetic',
          origin: DataOrigin.persisted,
          fetchedAt: DateTime(2026, 9, 20),
          complete: true,
          savedForOffline: true,
        ),
      ),
    );
    expect(find.text('合成历史运动'), findsOneWidget);
    expect(find.text('打卡记录读取失败'), findsOneWidget);
  });

  testWidgets('部分统计不显示默认零且不冒称记录加载失败', (tester) async {
    await _open(tester, partial: true);
    expect(find.text('统计尚未确认'), findsNothing);
    expect(find.text('本学期认定次数 0 次'), findsNothing);
    expect(find.text('打卡记录读取失败'), findsNothing);
    expect(find.text('合成历史运动'), findsOneWidget);
  });

  testWidgets('阳光首页搜索保留原记录编号和图片数量等低频字段能力', (tester) async {
    await _open(tester);
    await tester.enterText(searchField, '101');
    await tester.pumpAndSettle();
    await closeQueryPanel(tester);
    expect(find.text('合成历史运动'), findsOneWidget);
    await tester.enterText(searchField, '图片数量');
    await tester.pumpAndSettle();
    await closeQueryPanel(tester);
    expect(find.text('合成历史运动'), findsOneWidget);
  });
  testWidgets('阳光旧首页先概要再记录，项目只在新增入口打开后出现', (tester) async {
    await _open(tester);
    expect(find.text('本学期认定次数 0 次'), findsOneWidget);
    expect(find.text('本周打卡 0 / 3'), findsOneWidget);
    expect(find.text('打卡记录'), findsOneWidget);
    expect(find.text('合成历史运动'), findsOneWidget);
    expect(find.text('合成运动项目'), findsNothing);
    expect(find.widgetWithText(TextField, '开始时间'), findsNothing);
    expect(find.textContaining('2 张图片'), findsOneWidget);
    expect(find.textContaining('未分享'), findsOneWidget);
    await tester.tap(find.byTooltip('新增打卡'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '填写阳光打卡信息'), findsOneWidget);
    await tester.tap(find.text('选择运动项目'));
    await tester.pumpAndSettle();
    expect(find.text('合成运动项目'), findsOneWidget);
    await tester.tap(find.text('合成运动项目'));
    await tester.pumpAndSettle();
    expect(find.text('填写阳光打卡信息'), findsOneWidget);
    expect(find.widgetWithText(TextField, '开始时间'), findsOneWidget);
  });
  testWidgets('废弃的首页阳光读取保留内容，继任读取成功前不可新增打卡', (tester) async {
    const limit = Duration(seconds: 5);
    late final AsyncPause reading;
    late final AsyncPause factory;
    final previous = _RebuildingYgdkBackend();
    final controller = (await tester.runAsync(() async {
      reading = AsyncPause();
      factory = AsyncPause();
      final app = AppController(
        backend: previous,
        backendFactory: () async {
          await factory.pause();
          return _RebuildingYgdkBackend();
        },
        localAccountStore: await support.savedAccounts(),
      );
      await app.initialize().timeout(limit);
      await app.recoverSession(refreshHomeAfter: false).timeout(limit);
      await app.retryFeature(FeatureId.ygdk).timeout(limit);
      return app;
    }))!;
    addTearDown(controller.dispose);
    final draft = YgdkFormDraft();
    addTearDown(draft.dispose);

    Future<void> mountSnapshot() async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: YgdkHomeFlow(
              snapshot: controller.snapshots[FeatureId.ygdk]!,
              formContext: YgdkFormContext(draft: draft),
              query: const FeatureQuery(),
              cacheEpoch: 0,
              filter: '',
              fallback: const SizedBox.shrink(),
              onSubmit: (_) async => throw StateError('禁止提交'),
            ),
          ),
        ),
      );
      await tester.pump();
    }

    VoidCallback? addAction() => tester
        .widget<FloatingActionButton>(
          find.byWidgetPredicate(
            (widget) =>
                widget is FloatingActionButton && widget.tooltip == '新增打卡',
          ),
        )
        .onPressed;
    Future<void>? pending;
    Future<void>? recovering;
    var readReleased = false;
    try {
      await mountSnapshot();
      expect(addAction(), isNotNull);
      await tester.runAsync(() async {
        previous.pause = reading;
        pending = controller.retryFeature(FeatureId.ygdk);
        await reading.reached.timeout(limit);
        previous.authError = const BackendException(
          UbaaErrorCode.internalError,
          clientDisposed: true,
        );
        recovering = controller.recoverSession(refreshHomeAfter: false);
        await factory.reached.timeout(limit);
        reading.release();
        readReleased = true;
        await pending!.timeout(limit);
      });
      await mountSnapshot();
      final stale = controller.snapshots[FeatureId.ygdk]!;
      expect(stale.status, FeatureLoadStatus.stale);
      expect(stale.details.single.title, '合成运动项目');
      expect(find.text('合成历史运动'), findsOneWidget);
      expect([
        for (final snapshots in [
          controller.homeSnapshots,
          controller.snapshots,
        ])
          snapshots[FeatureId.ygdk]!.details.single.action<YgdkSubmitAction>(),
        addAction(),
      ], everyElement(isNull));
    } finally {
      await tester.runAsync(() async {
        if (!readReleased) reading.release();
        factory.release();
        await pending?.timeout(limit);
        await recovering?.timeout(limit);
      });
    }
    await tester.runAsync(
      () => controller.retryFeature(FeatureId.ygdk).timeout(limit),
    );
    await mountSnapshot();
    expect(addAction(), isNotNull);
  });

  testWidgets('阳光记录局部失败保留概要并显示重试，不伪装没有记录', (tester) async {
    await _open(
      tester,
      records: const YgdkHomeRecords(
        page: 1,
        size: 20,
        errorCode: UbaaErrorCode.networkError,
      ),
    );
    expect(find.text('本学期认定次数 0 次'), findsOneWidget);
    expect(find.text('打卡记录读取失败'), findsOneWidget);
    expect(find.text('暂无打卡记录'), findsNothing);
    expect(find.text('重试'), findsOneWidget);
  });
  testWidgets('阳光记录低频编号与未知状态进详情，跨天结束日期不丢失', (tester) async {
    await _open(tester);
    expect(find.textContaining('9月10日 00:30'), findsOneWidget);
    expect(find.text('记录编号'), findsNothing);
    await tester.tap(find.widgetWithText(Card, '合成历史运动'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('记录编号'), findsNothing);
    expect(find.text('999'), findsNothing);
    expect(find.byType(Image), findsNothing);
  });
}

const _records = YgdkHomeRecords(
  page: 1,
  size: 20,
  total: 1,
  hasMore: false,
  content: [
    YgdkRecordPresentation(
      recordId: 101,
      itemId: 7,
      itemName: '合成历史运动',
      startTime: '2026-09-09 23:30',
      endTime: '2026-09-10 00:30',
      place: '合成操场',
      imageCount: 2,
      isOpen: false,
      state: 999,
      createdAtLabel: '合成提交时间',
    ),
  ],
);
Future<void> _open(
  WidgetTester tester, {
  int? termCount = 0,
  int? termTarget,
  YgdkHomeRecords records = _records,
  bool partial = false,
  int classifyId = 31,
  bool navigate = true,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(402, 874);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MaterialApp(
      home: coordinatedShell(
        initialDestination: UiDestination.campus,
        user: const UserSummary(username: 'synthetic'),
        snapshots: {
          for (final id in FeatureId.values)
            id: FeatureSnapshot(
              feature: id,
              status: partial && id == FeatureId.ygdk
                  ? FeatureLoadStatus.stale
                  : FeatureLoadStatus.success,
              evidence: partial && id == FeatureId.ygdk
                  ? DataEvidence(
                      accountId: 'synthetic',
                      origin: DataOrigin.online,
                      fetchedAt: DateTime(2026, 9, 22),
                      complete: false,
                      savedForOffline: true,
                    )
                  : null,
              overview: id == FeatureId.ygdk
                  ? YgdkOverview(
                      termCount: termCount,
                      termTarget: termTarget,
                      weekCount: 0,
                      weekTarget: 3,
                      classifyId: classifyId,
                      classifyName: '合成体育',
                      defaultItemId: 7,
                      defaultItemName: '合成运动项目',
                      records: records,
                    )
                  : null,
              details: id == FeatureId.ygdk
                  ? [
                      FeatureDetail(
                        title: '合成运动项目',
                        presentation: YgdkItemPresentation(
                          itemId: 7,
                          name: '合成运动项目',
                        ),
                        actions: [
                          YgdkSubmitAction(
                            classifyId: classifyId,
                            itemId: 7,
                            eligibility: ActionEligibility.allowed,
                          ),
                        ],
                      ),
                    ]
                  : const [],
              readContext: FeatureReadContext(
                query: const FeatureQuery(),
                requestRevision: 1,
              ),
              resolvedRoute: ConnectionMode.direct,
            ),
        },
        routePolicy: RoutePolicy.direct,
        onRefresh: () async {},
        onRetryFeature: (_) async {},
        onFeatureQuery: (_, __) async {},
        onPrepareBykcWrite: (_, __) async => throw StateError('禁止写入'),
        onPrepareYgdkSubmitWrite: (_) async => throw StateError('禁止写入'),
        onPickYgdkPhoto: () async => null,
        onRefreshYgdkAfterWrite: ({required expectedRoute}) async {},
        onDiscardWriteIntent: (_) async {},
        onCommitWrite: (_) async => throw StateError('禁止提交'),
        onLogout: () async {},
        onLogoutAndClearAccount: () async {},
        onRoutePolicyChanged: (_) {},
      ),
    ),
  );
  await tester.pumpAndSettle();
  if (navigate) await openFeature(tester, FeatureId.ygdk);
}

class _RebuildingYgdkBackend extends support.FakeRecoveryBackend {
  AsyncPause? pause;

  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async {
    if (feature != FeatureId.ygdk) return const FeatureResult.empty();
    final wait = pause;
    pause = null;
    await wait?.pause();
    return FeatureResult.success(
      resolvedRoute: ConnectionMode.direct,
      evidence: DataEvidence(
        accountId: 'synthetic',
        origin: DataOrigin.online,
        fetchedAt: DateTime(2026, 9, 22),
        complete: true,
        savedForOffline: false,
      ),
      details: const [
        FeatureDetail(
          title: '合成运动项目',
          actions: [
            YgdkSubmitAction(
              classifyId: 31,
              itemId: 7,
              eligibility: ActionEligibility.allowed,
            ),
          ],
        ),
      ],
      overview: const YgdkOverview(
        termCount: 1,
        classifyId: 31,
        classifyName: '合成体育',
        defaultItemId: 7,
        defaultItemName: '合成运动项目',
        records: _records,
      ),
    );
  }
}
