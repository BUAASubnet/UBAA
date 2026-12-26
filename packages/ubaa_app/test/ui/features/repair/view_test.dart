import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/repair/access.dart';
import 'package:ubaa_app/src/ui/features/repair/view.dart';

RepairRecord _record(String id) => RepairRecord(
  kind: RepairKind.repair,
  billId: id,
  billNo: 'BILL-$id',
  status: '处理中',
  fields: const [RepairField(label: '地址', value: '合成地址')],
  photos: const [],
);

RepairResult<RepairPage> _page(List<RepairRecord> records) => RepairResult(
  RepairPage(kind: RepairKind.repair, items: records),
  ConnectionMode.direct,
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
  Future<RepairResult<RepairPage>> Function()? onList;
  Future<RepairResult<RepairDetail>> Function(String id)? onDetail;
  final detailCalls = <String>[];

  @override
  Future<RepairResult<RepairPage>> list(RepairListQuery query) =>
      onList?.call() ?? Future.value(_page(const []));

  @override
  Future<RepairResult<RepairDetail>> detail(
    RepairListQuery query, {
    required String billId,
    required String billNo,
  }) {
    detailCalls.add(billId);
    return onDetail?.call(billId) ??
        Future.value(RepairResult(_detail(billId), ConnectionMode.direct));
  }

  @override
  Future<RepairResult<RepairReviewView>> review(
    RepairListQuery query,
    RepairReviewTarget target,
  ) async => RepairResult(
    RepairReviewView(
      target: target,
      state: reviewState,
      scores: reviewState == RepairReviewState.readOnly
          ? const RepairScores(attitude: 5, efficiency: 4, quality: 5)
          : null,
      content: '',
    ),
    ConnectionMode.direct,
  );

  @override
  Future<RepairResult<RepairReviewView>> reviewSubmit(
    RepairListQuery query,
    RepairReviewInput input,
    ConnectionMode expectedRoute,
  ) => throw UnimplementedError();

  @override
  Future<RepairResult<List<RepairOption>>> campuses() async => RepairResult(
    const [RepairOption(id: 'campus', name: '测试校区')],
    ConnectionMode.direct,
  );

  @override
  Future<RepairResult<List<RepairOption>>> communities(String orgId) async =>
      RepairResult(
        List.generate(
          100,
          (index) => RepairOption(id: '$index', name: '社区$index'),
        ),
        ConnectionMode.direct,
      );

  @override
  Future<RepairResult<List<RepairOption>>> buildings(
    String orgId,
    String communityId,
  ) => throw UnimplementedError();

  @override
  Future<RepairResult<RepairRequestForm>> requestForm() =>
      throw UnimplementedError();

  @override
  Future<RepairResult<RepairAppointmentForm>> appointmentForm() async =>
      RepairResult(
        const RepairAppointmentForm(
          minDate: '2026-12-26',
          maxDate: '2026-12-29',
        ),
        ConnectionMode.direct,
      );

  @override
  Future<RepairResult<RepairCreated>> create(
    RepairCreateInput input,
    ConnectionMode expectedRoute,
  ) => throw UnimplementedError();

  @override
  Future<RepairResult<RepairImage>> photo(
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
    final detail = Completer<RepairResult<RepairDetail>>();
    service.onDetail = (_) => detail.future;
    await tester.tap(find.text('查看详情'));
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    detail.complete(RepairResult(_detail('1'), ConnectionMode.direct));
    await tester.pumpAndSettle();
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('收起详情'), findsOneWidget);
    expect(service.detailCalls, ['1']);
  });
}
