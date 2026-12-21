import 'package:ubaa_app/src/ui/features/ygdk/home_flow.dart';
import 'package:ubaa_app/src/ui/write/ygdk/draft.dart';
import 'package:ubaa_app/ui.dart' show UiDestination;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_test_support/navigation.dart';
import '../../support/write_harness.dart';

void main() {
  testWidgets('在线概览学期次数未知时不显示零次进度', (tester) async {
    await _open(tester, termCount: null, termTarget: 16);
    expect(find.text('本学期认定次数 --'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
  });
  for (final isEmpty in [true, false]) {
    testWidgets(isEmpty ? '记录部分空页不冒称没有记录且不显示零次统计' : '部分统计不显示默认零且不冒称记录加载失败', (
      tester,
    ) async {
      await _open(
        tester,
        partial: !isEmpty,
        records: YgdkHomeRecords(
          page: 1,
          size: 20,
          classifyId: 31,
          content: isEmpty ? const [] : _records.content,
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
      expect(find.text('打卡记录读取失败'), findsNothing);
      if (!isEmpty) {
        expect(find.text('本学期认定次数 0 次'), findsNothing);
        expect(find.text('合成历史运动'), findsOneWidget);
      }
    });
  }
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

  testWidgets('阳光首页搜索按记录编号过滤低频字段并排除不匹配记录', (tester) async {
    await _open(
      tester,
      records: YgdkHomeRecords(
        page: 1,
        size: 20,
        total: 2,
        hasMore: false,
        content: [
          ..._records.content,
          const YgdkRecordPresentation(
            recordId: 102,
            itemId: 7,
            itemName: '不匹配的运动',
            startTime: '2026-09-09 20:00',
            endTime: '2026-09-09 21:00',
            place: '合成操场',
            imageCount: 1,
            isOpen: false,
            state: 999,
            createdAtLabel: '合成提交时间',
          ),
        ],
      ),
    );
    await tester.enterText(searchField, '101');
    await tester.pumpAndSettle();
    await closeQueryPanel(tester);
    expect(find.text('合成历史运动'), findsOneWidget);
    expect(find.text('不匹配的运动'), findsNothing);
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
  testWidgets('旧的阳光快照保留展示内容，非成功态恢复前禁用新增打卡', (tester) async {
    final draft = YgdkFormDraft();
    addTearDown(draft.dispose);
    FeatureSnapshot makeYgdk(
      FeatureLoadStatus status, {
      bool allowAction = true,
    }) => FeatureSnapshot(
      feature: FeatureId.ygdk,
      status: status,
      overview: const YgdkOverview(
        termCount: 0,
        weekCount: 0,
        weekTarget: 3,
        classifyId: 31,
        classifyName: '合成体育',
        defaultItemId: 7,
        defaultItemName: '合成运动项目',
        records: _records,
      ),
      details: [
        FeatureDetail(
          title: '合成运动项目',
          actions: [
            if (allowAction)
              const YgdkSubmitAction(
                classifyId: 31,
                itemId: 7,
                eligibility: ActionEligibility.allowed,
              ),
          ],
        ),
      ],
    );

    final snapshot = ValueNotifier<FeatureSnapshot>(
      makeYgdk(FeatureLoadStatus.success),
    );
    addTearDown(snapshot.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<FeatureSnapshot>(
            valueListenable: snapshot,
            builder: (context, current, _) => YgdkHomeFlow(
              snapshot: current,
              formContext: YgdkFormContext(draft: draft),
              query: const FeatureQuery(),
              cacheEpoch: 0,
              filter: '',
              fallback: const SizedBox.shrink(),
              onSubmit: (_) async => throw StateError('禁止提交'),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    VoidCallback? addAction() => tester
        .widget<FloatingActionButton>(
          find.byWidgetPredicate(
            (widget) =>
                widget is FloatingActionButton && widget.tooltip == '新增打卡',
          ),
        )
        .onPressed;

    expect(addAction(), isNotNull);
    snapshot.value = makeYgdk(FeatureLoadStatus.stale, allowAction: false);
    await tester.pump();
    expect(find.text('合成历史运动'), findsOneWidget);
    expect(addAction(), isNull);
    snapshot.value = makeYgdk(FeatureLoadStatus.success, allowAction: true);
    await tester.pump();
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
        onRefresh: () async {},
        onRetryFeature: (_) async {},
        onFeatureQuery: (_, __) async {},
        onBykcCourseAction: (_, __) async => throw StateError('禁止写入'),
        onSubmitYgdk: (_) async => throw StateError('禁止写入'),
        onPickYgdkPhoto: () async => null,
        onLogout: () async {},
        onLogoutAndClearAccount: () async {},
      ),
    ),
  );
  await tester.pumpAndSettle();
  if (navigate) await openFeature(tester, FeatureId.ygdk);
}
