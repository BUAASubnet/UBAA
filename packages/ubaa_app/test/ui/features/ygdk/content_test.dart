import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/ygdk/page.dart';
import 'package:ubaa_app/ubaa_app.dart' show ResourceStore, YgdkRecordsKey;
import 'package:ubaa_app/ui.dart' show UiDestination;
import 'package:ubaa_test_support/navigation.dart';
import '../../support/write_harness.dart';

final _resourceSearchField = find.byKey(
  const ValueKey<String>('resource-search-field'),
);

const _sampleRecord = YgdkRecord(
  recordId: 101,
  itemId: 7,
  itemName: '合成历史运动',
  startTime: '2026-09-09 23:30',
  endTime: '2026-09-10 00:30',
  place: '合成操场',
  images: <String>['a.png', 'b.png'],
  isOpen: false,
  state: 999,
  createdAtLabel: '合成提交时间',
);

const _sampleRecordsPage = YgdkRecordsPage(
  content: <YgdkRecord>[_sampleRecord],
  total: 1,
  page: 1,
  size: 20,
  hasMore: false,
);

YgdkOverview _makeOverview({
  int? termCount = 0,
  int? termTarget,
  int classifyId = 31,
  bool complete = true,
  bool retainedCounts = false,
  bool allowAction = true,
}) => YgdkOverview(
  complete: complete,
  retainedCounts: retainedCounts,
  summary: YgdkTermSummary(
    termCount: termCount ?? 0,
    termCountUnobserved: termCount == null,
    termTarget: termTarget,
    weekCount: 0,
    weekTarget: 3,
  ),
  classifyId: classifyId,
  classifyName: '合成体育',
  defaultItemId: 7,
  defaultItemName: '合成运动项目',
  items: [
    YgdkItem(
      itemId: 7,
      name: '合成运动项目',
      submitEligibility: allowAction
          ? ActionEligibility.allowed
          : ActionEligibility.unknown,
      submitTarget: allowAction
          ? YgdkSubmitTarget(classifyId: classifyId, itemId: 7)
          : null,
    ),
  ],
);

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
        recordsResult: ReadResult<YgdkRecordsPage>(
          resolvedRoute: ConnectionMode.direct,
          data: YgdkRecordsPage(
            content: isEmpty
                ? const <YgdkRecord>[]
                : _sampleRecordsPage.content,
            total: isEmpty ? 0 : 1,
            page: 1,
            size: 20,
            hasMore: false,
          ),
          pagination: PageInfo(
            page: 1,
            size: 20,
            total: isEmpty ? 0 : 1,
            hasMore: false,
          ),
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
    final store = await _open(tester);
    expect(find.text('合成历史运动'), findsOneWidget);

    final now = DateTime.now();
    store.ygdk.seed(
      ReadResult<YgdkOverview>(
        resolvedRoute: ConnectionMode.direct,
        data: _makeOverview(classifyId: 32),
      ),
      updatedAt: now,
    );
    store
        .dynamicSlot<ReadResult<YgdkRecordsPage>>(const YgdkRecordsKey())
        .recordFailure(
          const UiError(
            code: UbaaErrorCode.networkError,
            title: '网络错误',
            message: '请重试',
          ),
        );
    await tester.pumpAndSettle();
    expect(find.text('合成历史运动'), findsNothing);
    expect(find.text('打卡记录读取失败'), findsOneWidget);
  });

  testWidgets('首次记录刷新失败仍展示持久缓存中的同分类内容', (tester) async {
    await _open(
      tester,
      recordsResult: ReadResult<YgdkRecordsPage>(
        resolvedRoute: ConnectionMode.direct,
        data: _sampleRecordsPage,
        pagination: const PageInfo(page: 1, size: 20, total: 1, hasMore: false),
        evidence: DataEvidence(
          accountId: 'synthetic',
          origin: DataOrigin.persisted,
          fetchedAt: DateTime(2026, 9, 20),
          complete: true,
          savedForOffline: true,
        ),
      ),
      recordsFailure: const UiError(
        code: UbaaErrorCode.networkError,
        title: '网络错误',
        message: '请重试',
      ),
    );
    expect(find.text('合成历史运动'), findsOneWidget);
    expect(find.text('打卡记录读取失败'), findsOneWidget);
  });

  testWidgets('阳光首页搜索按记录编号过滤低频字段并排除不匹配记录', (tester) async {
    await _open(
      tester,
      recordsResult: const ReadResult<YgdkRecordsPage>(
        resolvedRoute: ConnectionMode.direct,
        data: YgdkRecordsPage(
          page: 1,
          size: 20,
          total: 2,
          hasMore: false,
          content: [
            _sampleRecord,
            YgdkRecord(
              recordId: 102,
              itemId: 7,
              itemName: '不匹配的运动',
              startTime: '2026-09-09 20:00',
              endTime: '2026-09-09 21:00',
              place: '合成操场',
              images: <String>['only.png'],
              isOpen: false,
              state: 999,
              createdAtLabel: '合成提交时间',
            ),
          ],
        ),
        pagination: PageInfo(page: 1, size: 20, total: 2, hasMore: false),
      ),
    );
    await tester.enterText(_resourceSearchField, '101');
    await tester.pumpAndSettle();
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
    final store = ResourceStore();
    addTearDown(store.dispose);
    final now = DateTime.now();
    store.ygdk.seed(
      ReadResult<YgdkOverview>(
        resolvedRoute: ConnectionMode.direct,
        data: _makeOverview(allowAction: true),
      ),
      updatedAt: now,
    );
    store
        .dynamicSlot<ReadResult<YgdkRecordsPage>>(const YgdkRecordsKey())
        .seed(
          const ReadResult<YgdkRecordsPage>(
            resolvedRoute: ConnectionMode.direct,
            data: _sampleRecordsPage,
            pagination: PageInfo(page: 1, size: 20, total: 1, hasMore: false),
          ),
          updatedAt: now,
        );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: YgdkPage(
            store: store,
            cacheEpoch: 0,
            reminder: (settings: null, error: null, onChanged: null),
            onSubmit: (_) async => throw StateError('禁止提交'),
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
    store.ygdk.seed(
      ReadResult<YgdkOverview>(
        resolvedRoute: ConnectionMode.direct,
        data: _makeOverview(allowAction: false),
      ),
      updatedAt: now,
      stale: true,
    );
    await tester.pump();
    expect(find.text('合成历史运动'), findsOneWidget);
    expect(addAction(), isNull);

    store.ygdk.seed(
      ReadResult<YgdkOverview>(
        resolvedRoute: ConnectionMode.direct,
        data: _makeOverview(allowAction: true),
      ),
      updatedAt: now,
      stale: false,
    );
    await tester.pump();
    expect(addAction(), isNotNull);
  });

  testWidgets('阳光记录局部失败保留概要并显示重试，不伪装没有记录', (tester) async {
    await _open(
      tester,
      recordsResult: null,
      recordsFailure: const UiError(
        code: UbaaErrorCode.networkError,
        title: '网络错误',
        message: '请重试',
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

Future<ResourceStore> _open(
  WidgetTester tester, {
  int? termCount = 0,
  int? termTarget,
  ReadResult<YgdkRecordsPage>? recordsResult =
      const ReadResult<YgdkRecordsPage>(
        resolvedRoute: ConnectionMode.direct,
        data: _sampleRecordsPage,
        pagination: PageInfo(page: 1, size: 20, total: 1, hasMore: false),
      ),
  UiError? recordsFailure,
  bool partial = false,
  int classifyId = 31,
  bool navigate = true,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(402, 874);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);

  final store = ResourceStore();
  addTearDown(store.dispose);
  final now = DateTime.now();
  store.ygdk.seed(
    ReadResult<YgdkOverview>(
      resolvedRoute: ConnectionMode.direct,
      data: _makeOverview(
        termCount: termCount,
        termTarget: termTarget,
        classifyId: classifyId,
        complete: !partial,
      ),
      evidence: partial
          ? DataEvidence(
              accountId: 'synthetic',
              origin: DataOrigin.online,
              fetchedAt: DateTime(2026, 9, 22),
              complete: false,
              savedForOffline: true,
            )
          : null,
    ),
    updatedAt: now,
    stale: partial,
  );
  final recordsSlot = store.dynamicSlot<ReadResult<YgdkRecordsPage>>(
    const YgdkRecordsKey(),
  );
  if (recordsResult != null) {
    recordsSlot.seed(recordsResult, updatedAt: now);
  }
  if (recordsFailure != null) {
    recordsSlot.recordFailure(recordsFailure);
  }

  await tester.pumpWidget(
    MaterialApp(
      home: coordinatedShell(
        initialDestination: UiDestination.campus,
        user: const UserSummary(username: 'synthetic'),
        store: store,
        snapshots: {
          for (final id in FeatureId.values)
            id: FeatureSnapshot(feature: id, status: FeatureLoadStatus.success),
        },
        onRefresh: () async {},
        onRetryFeature: (_) async {},
        onFeatureQuery: (_, _) async {},
        onBykcCourseAction: (_, _) async => throw StateError('禁止写入'),
        onSubmitYgdk: (_) async => throw StateError('禁止写入'),
        onPickYgdkPhoto: () async => null,
        onLogout: () async {},
        onLogoutAndClearAccount: () async {},
      ),
    ),
  );
  await tester.pumpAndSettle();
  if (navigate) await openFeature(tester, FeatureId.ygdk);
  return store;
}
