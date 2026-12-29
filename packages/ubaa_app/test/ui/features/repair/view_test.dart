import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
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
  Future<ReadResult<List<RepairOption>>> Function()? onCampuses;
  Future<ReadResult<RepairAppointmentForm>> Function()? onAppointmentForm;
  Future<ReadResult<RepairCreated>> Function()? onCreate;
  Future<ReadResult<RepairReviewView>> Function(
    RepairListQuery query,
    RepairReviewInput input,
    ConnectionMode expectedRoute,
  )?
  onReviewSubmit;
  final detailCalls = <String>[];
  final listQueries = <RepairListQuery>[];

  @override
  Future<ReadResult<RepairPage>> list(RepairListQuery query) {
    listQueries.add(query);
    return onList?.call() ?? Future.value(_page(const []));
  }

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
  Future<ReadResult<List<RepairOption>>> campuses() =>
      onCampuses?.call() ??
      Future.value(
        const ReadResult(
          data: [RepairOption(id: 'campus', name: '测试校区')],
          resolvedRoute: ConnectionMode.direct,
        ),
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
  ) async => const ReadResult(
    data: [RepairOption(id: 'b-1', name: '测试楼')],
    resolvedRoute: ConnectionMode.direct,
  );

  @override
  Future<ReadResult<RepairRequestForm>> requestForm() =>
      throw UnimplementedError();

  @override
  Future<ReadResult<RepairAppointmentForm>> appointmentForm() =>
      onAppointmentForm?.call() ??
      Future.value(
        const ReadResult(
          data: RepairAppointmentForm(
            minDate: '2026-12-26',
            maxDate: '2026-12-29',
          ),
          resolvedRoute: ConnectionMode.direct,
        ),
      );

  @override
  Future<ReadResult<RepairCreated>> create(
    RepairCreateInput input,
    ConnectionMode expectedRoute,
  ) => onCreate?.call() ?? (throw UnimplementedError());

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

  testWidgets('默认查询近 3 月且空态可一键切换近 1 年', (tester) async {
    final service = _Service();
    await _pump(tester, service);
    final initial = service.listQueries.single;
    final start = DateTime.parse('${initial.start}-01');
    final end = DateTime.parse('${initial.end}-01');
    final months = (end.year - start.year) * 12 + (end.month - start.month) + 1;
    expect(months, 3);
    expect(find.text('查看近 1 年记录'), findsOneWidget);

    await tester.tap(find.text('查看近 1 年记录'));
    await tester.pumpAndSettle();
    final expanded = service.listQueries.last;
    final eStart = DateTime.parse('${expanded.start}-01');
    final eEnd = DateTime.parse('${expanded.end}-01');
    expect(
      (eEnd.year - eStart.year) * 12 + (eEnd.month - eStart.month) + 1,
      12,
    );
    expect(find.text('查看近 1 年记录'), findsNothing);
  });

  testWidgets('加载中可切换分类并丢弃迟到响应', (tester) async {
    final repairGate = Completer<ReadResult<RepairPage>>();
    final service = _Service()..onList = () => repairGate.future;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(
          body: RepairView(access: RepairAccess(service: service)),
        ),
      ),
    );
    await tester.pump();
    service.onList = () async => ReadResult(
      data: RepairPage(
        kind: RepairKind.request,
        items: const [
          RepairRecord(
            kind: RepairKind.request,
            billId: 'req-1',
            billNo: 'REQ-1',
            status: '已回复',
            fields: [],
            photos: [],
          ),
        ],
      ),
      resolvedRoute: ConnectionMode.direct,
    );
    await tester.tap(find.text('咨询诉求'));
    await tester.pumpAndSettle();
    repairGate.complete(_page([_record('late')]));
    await tester.pumpAndSettle();
    expect(find.text('REQ-1'), findsOneWidget);
    expect(find.text('BILL-late'), findsNothing);
  });

  testWidgets('绑定 ResourceStore 后重开直接命中新鲜缓存', (tester) async {
    final store = ResourceStore();
    addTearDown(store.dispose);
    final service = _Service()..onList = () async => _page([_record('cached')]);
    final access = RepairAccess(service: service);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RepairView(access: access, store: store, scopeKey: 'acct-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('BILL-cached'), findsOneWidget);
    expect(service.listQueries, hasLength(1));

    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: RepairView(access: access, store: store, scopeKey: 'acct-1'),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('BILL-cached'), findsOneWidget);
    expect(service.listQueries, hasLength(1));
  });

  testWidgets('新建报修初始化并发请求校区与预约范围', (tester) async {
    final campusesGate = Completer<ReadResult<List<RepairOption>>>();
    var formRequestedBeforeCampusesDone = false;
    final service = _Service()
      ..onCampuses = (() => campusesGate.future)
      ..onAppointmentForm = () async {
        formRequestedBeforeCampusesDone = !campusesGate.isCompleted;
        return const ReadResult(
          data: RepairAppointmentForm(
            minDate: '2026-12-26',
            maxDate: '2026-12-29',
          ),
          resolvedRoute: ConnectionMode.direct,
        );
      };
    await tester.pumpWidget(
      MaterialApp(
        home: RepairCreatePage(
          kind: RepairKind.repair,
          access: RepairAccess(service: service),
        ),
      ),
    );
    await tester.pump();
    expect(formRequestedBeforeCampusesDone, isTrue);
    campusesGate.complete(
      const ReadResult(
        data: [RepairOption(id: 'campus', name: '测试校区')],
        resolvedRoute: ConnectionMode.direct,
      ),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('新建报修初始化并发失败时保留原始 UiError 提示', (tester) async {
    final service = _Service()
      ..onCampuses = () async {
        throw const UiError(
          code: UbaaErrorCode.networkError,
          title: '网络不可用',
          message: '学校服务暂不可达',
        );
      };
    await tester.pumpWidget(
      MaterialApp(
        home: RepairCreatePage(
          kind: RepairKind.repair,
          access: RepairAccess(service: service),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('学校服务暂不可达'), findsOneWidget);
    expect(find.text('表单读取失败，请重试'), findsNothing);
  });

  testWidgets('提交评价成功后标脏其他缓存时间范围，切换近 1 年会重新拉取', (tester) async {
    final store = ResourceStore();
    addTearDown(store.dispose);
    const target = RepairReviewTarget(
      kind: RepairKind.repair,
      billNo: 'BILL-1',
      clientCode: 'client',
    );
    const record = RepairRecord(
      kind: RepairKind.repair,
      billId: '1',
      billNo: 'BILL-1',
      status: '待评价',
      fields: [],
      photos: [],
      reviewTarget: target,
      reviewLabel: '评价',
    );
    var yearCalls = 0;
    final service = _Service()
      ..reviewState = RepairReviewState.editable
      ..onReviewSubmit = ((_, _, _) async => const ReadResult(
        data: RepairReviewView(
          target: target,
          state: RepairReviewState.readOnly,
          scores: RepairScores(attitude: 5, efficiency: 5, quality: 5),
          content: '',
        ),
        resolvedRoute: ConnectionMode.direct,
      ))
      ..onList = (() async => _page([record]));
    final listHook = service;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(
          body: RepairView(
            access: RepairAccess(service: listHook),
            store: store,
            scopeKey: 'acct-1',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('近 1 年'));
    await tester.pumpAndSettle();
    yearCalls = listHook.listQueries.length;

    await tester.tap(find.text('近 3 月'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('评价'));
    await tester.pumpAndSettle();
    for (final label in ['服务态度', '处理效率', '服务质量']) {
      await tester.tap(find.byTooltip('$label 5 星'));
      await tester.pump();
    }
    await tester.tap(find.widgetWithText(FilledButton, '提交评价'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '提交'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('近 1 年'));
    await tester.pumpAndSettle();
    expect(listHook.listQueries.length, greaterThan(yearCalls + 1));
  });
}
