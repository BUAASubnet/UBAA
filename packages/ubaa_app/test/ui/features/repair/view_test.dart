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
  ) => throw UnimplementedError();

  @override
  Future<RepairResult<RepairReviewView>> reviewSubmit(
    RepairListQuery query,
    RepairReviewInput input,
    ConnectionMode expectedRoute,
  ) => throw UnimplementedError();

  @override
  Future<RepairResult<List<RepairOption>>> campuses() =>
      throw UnimplementedError();

  @override
  Future<RepairResult<List<RepairOption>>> communities(String orgId) =>
      throw UnimplementedError();

  @override
  Future<RepairResult<List<RepairOption>>> buildings(
    String orgId,
    String communityId,
  ) => throw UnimplementedError();

  @override
  Future<RepairResult<RepairRequestForm>> requestForm() =>
      throw UnimplementedError();

  @override
  Future<RepairResult<RepairAppointmentForm>> appointmentForm() =>
      throw UnimplementedError();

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

Future<void> _pump(WidgetTester tester, _Service service) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.macOS),
      home: Scaffold(
        body: RepairView(access: RepairAccess(service: service)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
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
