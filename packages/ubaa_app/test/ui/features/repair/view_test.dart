import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/repair/access.dart';
import 'package:ubaa_app/src/ui/features/repair/view.dart';
import 'package:ubaa_app/src/ui/shared/loading.dart';

RepairRecord _record(String id) => RepairRecord(
  kind: RepairKind.repair,
  billId: id,
  billNo: 'BILL-$id',
  status: '处理中',
  fields: const [RepairField(label: '地址', value: '合成地址')],
  photos: const [],
);

ReadResult<RepairPage> _page(List<RepairRecord> records) => ReadResult(
  data: RepairPage(kind: RepairKind.repair, items: records),
  resolvedRoute: ConnectionMode.direct,
);

RepairDetail _detail(String id) => RepairDetail(
  kind: RepairKind.repair,
  billId: id,
  billNo: 'BILL-$id',
  fields: const [RepairField(label: '进度', value: '已受理')],
  photos: const [],
  progress: const [],
);

class _Service implements RepairService {
  RepairReviewState reviewState = RepairReviewState.readOnly;
  Future<ReadResult<RepairPage>> Function()? onList;
  Future<ReadResult<RepairDetail>> Function(String id)? onDetail;
  Future<ReadResult<RepairReviewView>> Function(
    RepairListQuery query,
    RepairReviewInput input,
    ConnectionMode expectedRoute,
  )?
  onReviewSubmit;
  final detailCalls = <String>[];

  @override
  Future<ReadResult<RepairPage>> list(RepairListQuery query) =>
      onList?.call() ?? Future.value(_page(const []));

  @override
  Future<ReadResult<RepairDetail>> detail(
    RepairListQuery query, {
    required String billId,
    required String billNo,
  }) {
    detailCalls.add(billId);
    return onDetail?.call(billId) ??
        Future.value(
          ReadResult(
            data: _detail(billId),
            resolvedRoute: ConnectionMode.direct,
          ),
        );
  }

  @override
  Future<ReadResult<RepairReviewView>> review(
    RepairListQuery query,
    RepairReviewTarget target,
  ) async => ReadResult(
    data: RepairReviewView(
      target: target,
      state: reviewState,
      scores: reviewState == RepairReviewState.readOnly
          ? const RepairScores(attitude: 5, efficiency: 4, quality: 5)
          : null,
      content: '',
    ),
    resolvedRoute: ConnectionMode.direct,
  );

  @override
  Future<ReadResult<RepairReviewView>> reviewSubmit(
    RepairListQuery query,
    RepairReviewInput input,
    ConnectionMode expectedRoute,
  ) =>
      onReviewSubmit?.call(query, input, expectedRoute) ??
      (throw UnimplementedError());

  @override
  Future<ReadResult<List<RepairOption>>> campuses() async => ReadResult(
    data: const [RepairOption(id: 'campus', name: '测试校区')],
    resolvedRoute: ConnectionMode.direct,
  );

  @override
  Future<ReadResult<List<RepairOption>>> communities(String orgId) async =>
      ReadResult(
        data: List.generate(
          100,
          (index) => RepairOption(id: '$index', name: '社区$index'),
        ),
        resolvedRoute: ConnectionMode.direct,
      );

  @override
  Future<ReadResult<List<RepairOption>>> buildings(
    String orgId,
    String communityId,
  ) => throw UnimplementedError();

  @override
  Future<ReadResult<RepairRequestForm>> requestForm() =>
      throw UnimplementedError();

  @override
  Future<ReadResult<RepairAppointmentForm>> appointmentForm() async =>
      ReadResult(
        data: const RepairAppointmentForm(
          minDate: '2026-12-26',
          maxDate: '2026-12-29',
        ),
        resolvedRoute: ConnectionMode.direct,
      );

  @override
  Future<ReadResult<RepairCreated>> create(
    RepairCreateInput input,
    ConnectionMode expectedRoute,
  ) => throw UnimplementedError();

  @override
  Future<ReadResult<RepairImage>> photo(
    RepairListQuery query, {
    required String billId,
    required String billNo,
    required String fileId,
  }) => throw UnimplementedError();
}

Future<void> _pump(
  WidgetTester tester,
  _Service service, {
  TargetPlatform platform = TargetPlatform.macOS,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: platform),
      home: Scaffold(
        body: RepairView(access: RepairAccess(service: service)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('照片无需展开详情，查看评价不可写，开放评价才允许选星', (tester) async {
    const target = RepairReviewTarget(
      kind: RepairKind.repair,
      billNo: 'BILL-1',
      clientCode: 'client',
    );
    const record = RepairRecord(
      kind: RepairKind.repair,
      billId: '1',
      billNo: 'BILL-1',
      status: '已完成',
      fields: [],
      photos: [RepairPhoto(fileId: 'photo', fileName: 'fixture.jpg')],
      reviewTarget: target,
      reviewLabel: '查看评价',
    );
    final service = _Service()..onList = () async => _page([record]);
    await _pump(tester, service, platform: TargetPlatform.android);
    expect(find.text('查看照片'), findsOneWidget);
    expect(service.detailCalls, isEmpty);
    await tester.tap(find.text('查看评价'));
    await tester.pumpAndSettle();
    expect(find.textContaining('学校仅提供查看'), findsOneWidget);
    expect(find.text('提交评价'), findsNothing);
    expect(find.byIcon(Icons.star), findsNWidgets(14));
    service.reviewState = RepairReviewState.editable;
    await tester.pumpWidget(
      MaterialApp(
        home: RepairReviewPage(
          access: RepairAccess(service: service),
          query: const RepairListQuery(
            kind: RepairKind.repair,
            start: '2026-12',
            end: '2026-12',
          ),
          target: target,
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final label in ['服务态度', '处理效率', '服务质量']) {
      await tester.tap(find.byTooltip('$label 4 星'));
      await tester.pump();
    }
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '提交评价'))
          .onPressed,
      isNotNull,
    );
  });

  testWidgets('报修地址按需展开，弹出键盘后保留选项和输入', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        home: RepairCreatePage(
          kind: RepairKind.repair,
          access: RepairAccess(service: _Service()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(InkWell, '校区'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('测试校区'));
    await tester.pumpAndSettle();
    expect(find.text('社区99', skipOffstage: false), findsNothing);
    await tester.enterText(find.byType(TextFormField).first, '合成房间');
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(find.text('合成房间'), findsOneWidget);
    expect(find.text('测试校区'), findsOneWidget);
  });

  testWidgets('手机空列表仍可切换类别并重试', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final service = _Service();
    await _pump(tester, service, platform: TargetPlatform.android);
    expect(find.text('暂无记录'), findsOneWidget);
    service.onList = () async => throw StateError('offline');
    await tester.tap(find.text('咨询诉求'));
    await tester.pumpAndSettle();
    service.onList = null;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('暂无记录'), findsOneWidget);
  });

  testWidgets('已有记录刷新失败时保留旧记录并显示重试', (tester) async {
    var fail = false;
    final service = _Service()
      ..onList = () async {
        if (fail) {
          throw const UiError(
            code: UbaaErrorCode.networkError,
            title: '网络不可用',
            message: '无法连接学校系统',
          );
        }
        return _page([_record('1')]);
      };
    await _pump(tester, service);
    fail = true;
    await tester.tap(find.byTooltip('刷新'));
    await tester.pumpAndSettle();
    expect(find.textContaining('刷新失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    fail = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.textContaining('刷新失败'), findsNothing);
  });

  testWidgets('列表刷新不会让在途详情永久停留在加载中', (tester) async {
    final service = _Service()..onList = () async => _page([_record('1')]);
    await _pump(tester, service);
    final detail = Completer<ReadResult<RepairDetail>>();
    service.onDetail = (_) => detail.future;
    await tester.tap(find.text('查看详情'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    detail.complete(
      ReadResult(data: _detail('1'), resolvedRoute: ConnectionMode.direct),
    );
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('收起详情'), findsOneWidget);
    expect(service.detailCalls, ['1']);
  });

  testWidgets('同账号重连保留已打开的新建表单且刷新失败保留旧记录', (tester) async {
    var fail = false;
    final service = _Service()
      ..onList = () async {
        if (fail) {
          throw const UiError(
            code: UbaaErrorCode.networkError,
            title: '网络不可用',
            message: '重连刷新失败',
          );
        }
        return _page([_record('1')]);
      };
    final access = RepairAccess(service: service);
    Widget buildApp({required bool connecting}) => MaterialApp(
      theme: ThemeData(platform: TargetPlatform.macOS),
      home: Scaffold(
        body: RepairView(
          access: access,
          scopeKey: 'acct-1',
          connecting: connecting,
        ),
      ),
    );
    await tester.pumpWidget(buildApp(connecting: false));
    await tester.pumpAndSettle();
    expect(find.text('BILL-1'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('repair-create')));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '报修'));
    await tester.pumpAndSettle();
    expect(find.text('新建报修'), findsOneWidget);
    fail = true;
    await tester.pumpWidget(buildApp(connecting: true));
    await tester.pump();
    await tester.pumpWidget(buildApp(connecting: false));
    await tester.pumpAndSettle();
    expect(find.text('新建报修'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('BILL-1'), findsOneWidget);
    expect(find.textContaining('重连刷新失败'), findsOneWidget);
  });

  testWidgets('连接中显示加载占位而非空态并禁用切换与日期筛选', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(
          body: RepairView(
            access: RepairAccess(service: _Service()),
            scopeKey: 'acct-1',
            connecting: true,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(LoadingPlaceholder), findsOneWidget);
    expect(find.text('暂无记录'), findsNothing);
    for (final chip in tester.widgetList<ChoiceChip>(find.byType(ChoiceChip))) {
      expect(chip.onSelected, isNull);
    }
    expect(
      tester.widget<ActionChip>(find.byType(ActionChip)).onPressed,
      isNull,
    );
  });

  testWidgets('评价提交中不闪现缺少评分提示且经过写锁包装', (tester) async {
    const target = RepairReviewTarget(
      kind: RepairKind.repair,
      billNo: 'BILL-1',
      clientCode: 'client',
    );
    final submitCompleter = Completer<ReadResult<RepairReviewView>>();
    var writeLocked = false;
    final service = _Service()
      ..reviewState = RepairReviewState.editable
      ..onReviewSubmit = (_, _, _) => submitCompleter.future;
    await tester.pumpWidget(
      MaterialApp(
        home: RepairReviewPage(
          access: RepairAccess(
            service: service,
            runWrite: <T>(run) async {
              writeLocked = true;
              try {
                return await run();
              } finally {
                writeLocked = false;
              }
            },
          ),
          query: const RepairListQuery(
            kind: RepairKind.repair,
            start: '2026-12',
            end: '2026-12',
          ),
          target: target,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('请选择三项评分后提交'), findsOneWidget);
    for (final label in ['服务态度', '处理效率', '服务质量']) {
      await tester.tap(find.byTooltip('$label 4 星'));
      await tester.pump();
    }
    expect(find.text('请选择三项评分后提交'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, '提交评价'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '提交'));
    await tester.pump();
    await tester.pump();
    expect(find.text('提交中…'), findsOneWidget);
    expect(find.text('请选择三项评分后提交'), findsNothing);
    expect(writeLocked, isTrue);
    submitCompleter.complete(
      ReadResult(
        data: const RepairReviewView(
          target: target,
          state: RepairReviewState.readOnly,
          scores: RepairScores(attitude: 4, efficiency: 4, quality: 4),
          content: '',
        ),
        resolvedRoute: ConnectionMode.direct,
      ),
    );
    await tester.pumpAndSettle();
    expect(writeLocked, isFalse);
  });

  testWidgets('选图抛出 FormatException 时提示格式错误而非相册权限错误', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: RepairCreatePage(
          kind: RepairKind.repair,
          access: RepairAccess(
            service: _Service(),
            pickPhoto: () async =>
                throw const FormatException('仅支持 JPEG 或 PNG 格式'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final addPhoto = find.textContaining('添加照片');
    await tester.scrollUntilVisible(
      addPhoto,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(addPhoto);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.text('仅支持 JPEG 或 PNG 格式'),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('仅支持 JPEG 或 PNG 格式'), findsOneWidget);
    expect(find.text('请检查相册权限后重试'), findsNothing);
  });
}
