import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/finance/view.dart';

FinanceIncome income(
  String id, {
  String? project = '助学金',
  String? description = '国家助学金',
  String? department,
  String? projectCode,
  String? projectName,
  int? amount = 100000,
  int? tax = 0,
  int? paid = 100000,
  String? rate,
  String? date = '2026-10-15',
  String? year = '2026',
  String? month = '10',
}) => FinanceIncome(
  id: id,
  project: project,
  description: description,
  department: department,
  projectCode: projectCode,
  projectName: projectName,
  amountCents: amount,
  taxCents: tax,
  paidCents: paid,
  taxRate: rate,
  recordedDate: date,
  year: year,
  month: month,
);

ReadResult<FinanceIncomes> snapshot(
  List<FinanceIncome> entries, {
  bool fromCache = false,
  CacheMaintenanceFailure? saveError,
}) => ReadResult(
  data: FinanceIncomes(entries: entries, total: entries.length),
  resolvedRoute: ConnectionMode.direct,
  evidence: DataEvidence(
    accountId: 'fixture',
    complete: true,
    fetchedAt: DateTime.utc(2026, 11, 8, 14, 30),
    origin: fromCache ? DataOrigin.persisted : DataOrigin.online,
    savedForOffline: saveError == null,
    cacheFailure: saveError,
  ),
);

FinancePrivateReimbursement privateReimbursement(
  String id, {
  String? summary = '合成报销',
  String? voucherNumber = 'PZ-001',
  String entryNumber = '1',
  int? balance = 50000,
  String? date = '2026-10-20',
  FinanceReimbursementStatus status = FinanceReimbursementStatus.success,
  String? statusText,
}) => FinancePrivateReimbursement(
  id: id,
  voucherDate: date,
  voucherNumber: voucherNumber,
  entryNumber: entryNumber,
  summary: summary,
  balanceCents: balance,
  counterparty: '合成单位',
  counterpartyBank: '合成银行',
  status: status,
  statusText: statusText,
);

ReadResult<FinancePrivateReimbursements> privateReimbursementSnapshot(
  List<FinancePrivateReimbursement> entries, {
  bool fromCache = false,
  CacheMaintenanceFailure? saveError,
}) => ReadResult(
  data: FinancePrivateReimbursements(entries: entries, total: entries.length),
  resolvedRoute: ConnectionMode.direct,
  evidence: DataEvidence(
    accountId: 'fixture',
    complete: true,
    fetchedAt: DateTime.utc(2026, 11, 8, 14, 30),
    origin: fromCache ? DataOrigin.persisted : DataOrigin.online,
    savedForOffline: saveError == null,
    cacheFailure: saveError,
  ),
);

class Service implements FinanceService {
  Future<ReadResult<FinanceIncomes>?> Function()? onCached;
  Future<ReadResult<FinanceIncomes>> Function()? onRefresh;
  Future<ReadResult<FinancePrivateReimbursements>?> Function()? onCachedPrivate;
  Future<ReadResult<FinancePrivateReimbursements>> Function()? onRefreshPrivate;
  int refreshes = 0;

  @override
  Future<ReadResult<FinanceIncomes>?> cached() =>
      onCached?.call() ?? Future.value(null);

  @override
  Future<ReadResult<FinanceIncomes>> refresh() {
    refreshes++;
    return onRefresh?.call() ?? Future.value(snapshot(const []));
  }

  @override
  Future<ReadResult<FinancePrivateReimbursements>?>
  cachedPrivateReimbursements() =>
      onCachedPrivate?.call() ?? Future.value(null);

  @override
  Future<ReadResult<FinancePrivateReimbursements>>
  refreshPrivateReimbursements() =>
      onRefreshPrivate?.call() ??
      Future.value(privateReimbursementSnapshot(const []));
}

Future<void> pump(
  WidgetTester tester,
  FinanceService? service, {
  Object? scopeKey,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.macOS),
      home: Scaffold(
        body: FinanceView(service: service, scopeKey: scopeKey),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('报销缓存超限时保留在线明细并展示统一存储空间不足提示', (tester) async {
    final service = Service()
      ..onRefresh = (() async => snapshot([income('inc')]))
      ..onRefreshPrivate = () async => privateReimbursementSnapshot([
        privateReimbursement('reimbursement'),
      ], saveError: CacheMaintenanceFailure.capacity);
    await pump(tester, service);
    expect(find.text('合成报销'), findsOneWidget);
    expect(find.text('国家助学金'), findsOneWidget);
    expect(find.text('手机存储空间不足，本次内容未能保存。'), findsOneWidget);
  });

  testWidgets('非容量类缓存保存失败时保留在线明细且不展示内部错误细节', (tester) async {
    final service = Service()
      ..onRefresh = (() async => snapshot([income('inc')]))
      ..onRefreshPrivate = () async => privateReimbursementSnapshot([
        privateReimbursement('reimbursement'),
      ], saveError: CacheMaintenanceFailure.busy);
    await pump(tester, service);
    expect(find.text('合成报销'), findsOneWidget);
    expect(find.text('国家助学金'), findsOneWidget);
    expect(find.textContaining('未能保存'), findsNothing);
  });

  testWidgets('连接恢复期间立即展示财务缓存，连接就绪后在线刷新', (tester) async {
    final records = snapshot([income('cached')], fromCache: true);
    final service = Service()
      ..onCached = (() async => records)
      ..onRefresh = () async => records;
    Future<void> mount(bool connecting) => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FinanceView(
            service: service,
            scopeKey: 'same-account',
            connecting: connecting,
          ),
        ),
      ),
    );
    await mount(true);
    await tester.pumpAndSettle();
    expect(find.text('国家助学金'), findsOneWidget);
    expect(service.refreshes, 0);
    await mount(false);
    await tester.pumpAndSettle();
    expect(find.text('国家助学金'), findsOneWidget);
    expect(service.refreshes, 1);
  });

  testWidgets('连接恢复后旧缓存读取失败不会重复刷新两类记录', (tester) async {
    final oldIncome = Completer<ReadResult<FinanceIncomes>?>();
    final oldPrivate = Completer<ReadResult<FinancePrivateReimbursements>?>();
    var privateRefreshes = 0;
    final service = Service()
      ..onCached = (() => oldIncome.future)
      ..onCachedPrivate = (() => oldPrivate.future)
      ..onRefreshPrivate = () async {
        privateRefreshes++;
        return privateReimbursementSnapshot([privateReimbursement('new')]);
      };
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: FinanceView(
            service: service,
            scopeKey: 'same',
            connecting: true,
          ),
        ),
      ),
    );
    service.onCached = null;
    service.onCachedPrivate = null;
    await pump(tester, service, scopeKey: 'same');
    expect(find.text('合成报销'), findsOneWidget);
    oldIncome.completeError(StateError('旧收入缓存不可用'));
    oldPrivate.completeError(StateError('旧报销缓存不可用'));
    await tester.pumpAndSettle();
    expect(service.refreshes, 1);
    expect(privateRefreshes, 1);
  });

  testWidgets('只有一个年份时展示全部记录，包括没有日期的报销', (tester) async {
    final service = Service()
      ..onRefreshPrivate = () async => privateReimbursementSnapshot([
        privateReimbursement('1', balance: 1000),
        privateReimbursement('2', balance: 3000, summary: '交通费', date: null),
      ]);
    await pump(tester, service);
    expect(find.text('交通费'), findsOneWidget);
    expect(find.text('¥40.00'), findsOneWidget);
  });

  testWidgets('报销款混入同一时间流、汇总卡无横线双行对齐，列表聚焦摘要与金额', (tester) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final service = Service()
      ..onRefresh = (() async =>
          snapshot([income('income', paid: 8000, amount: 10000, tax: 2000)]))
      ..onRefreshPrivate = () async => privateReimbursementSnapshot([
        privateReimbursement('01:PZ:2:', entryNumber: '2'),
      ]);

    await pump(tester, service);

    expect(find.text('2026年10月'), findsOneWidget);
    expect(find.text('国家助学金'), findsOneWidget);
    expect(find.text('合成报销'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '报销'), findsOneWidget);
    expect(find.text('报销'), findsNWidgets(2));
    expect(find.textContaining('合成单位'), findsNothing);
    expect(find.text('全部实发合计'), findsOneWidget);
    expect(find.text('收入 1 笔'), findsOneWidget);
    expect(find.text('应发 ¥100.00'), findsOneWidget);
    expect(find.text('扣税 ¥20.00'), findsWidgets);
    expect(find.text('报销 1 笔'), findsOneWidget);
    expect(find.text('合计 ¥500.00'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('应发 ¥100.00')).dx,
      tester.getTopLeft(find.text('合计 ¥500.00')).dx,
    );
    expect(find.text('实发 ¥80.00 · 报销 ¥500.00'), findsOneWidget);
    expect(find.text('¥580.00'), findsNothing);
    expect(
      tester.getTopLeft(find.text('合成报销')).dy,
      lessThan(tester.getTopLeft(find.text('国家助学金')).dy),
    );

    await tester.tap(find.text('合成报销'));
    await tester.pumpAndSettle();
    expect(find.text('报销金额'), findsOneWidget);
    expect(find.text('分录编号'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('对方单位'), findsOneWidget);
    expect(find.text('合成单位'), findsOneWidget);
    expect(find.text('交易状态'), findsOneWidget);
    expect(find.text('成功'), findsOneWidget);
    expect(find.text('01:PZ:2:'), findsNothing);
  });

  testWidgets('跨年报销筛选、类别切换及失败状态不计入报销合计', (tester) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final service = Service()
      ..onRefresh = (() async =>
          snapshot([income('inc-2026', paid: 20000, amount: 20000)]))
      ..onRefreshPrivate = () async => privateReimbursementSnapshot([
        privateReimbursement('01:PZ26:1:', summary: '当年成功报销', balance: 30000),
        privateReimbursement(
          '01:PZ26:2:',
          summary: '当年退票报销',
          balance: 90000,
          status: FinanceReimbursementStatus.failed,
          statusText: '失败',
        ),
        privateReimbursement(
          '01:PZ24:1:',
          summary: '往年差旅报销',
          balance: 45000,
          date: '2024-05-12',
        ),
      ]);

    await pump(tester, service);

    // 2026 年混排下：失败报销显示失败标签，且 900 元不计入 300 元的报销合计
    expect(find.text('失败'), findsOneWidget);
    expect(find.text('报销 2 笔'), findsOneWidget);
    expect(find.text('合计 ¥300.00'), findsOneWidget);
    expect(find.text('失败 1 笔'), findsOneWidget);
    expect(find.text('合计 ¥1,200.00'), findsNothing);

    // 切换到仅有报销记录的 2024 年：汇总卡自适应展示报销合计而非 0 元实发合计
    await tester.tap(find.widgetWithText(ChoiceChip, '2024年'));
    await tester.pumpAndSettle();
    expect(find.text('2024年报销合计'), findsOneWidget);
    expect(find.text('2024年实发合计'), findsNothing);
    expect(find.text('往年差旅报销'), findsOneWidget);
    expect(find.text('报销 ¥450.00'), findsOneWidget);

    // 切换到“报销”类别并查看全部年份：仅统计两笔成功报销（300 + 450 = 750 元）
    await tester.tap(find.widgetWithText(ChoiceChip, '全部'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, '报销'));
    await tester.pumpAndSettle();
    expect(find.text('全部报销合计'), findsOneWidget);
    expect(find.text('¥750.00'), findsOneWidget);
    expect(find.textContaining('成功 2 笔'), findsOneWidget);
    expect(find.textContaining('失败 1 笔'), findsOneWidget);
    expect(find.text('国家助学金'), findsNothing);

    // 切换到“学生收入”类别：仅展示学生收入
    await tester.tap(find.widgetWithText(ChoiceChip, '学生收入'));
    await tester.pumpAndSettle();
    expect(find.text('全部实发合计'), findsOneWidget);
    expect(find.text('国家助学金'), findsOneWidget);
    expect(find.text('当年成功报销'), findsNothing);
  });

  testWidgets('报销汇总和月度小计都排除未知状态与缺失金额，保留真实零元', (tester) async {
    final service = Service()
      ..onRefreshPrivate = () async => privateReimbursementSnapshot([
        privateReimbursement('1', summary: '差旅费', balance: 5000),
        privateReimbursement('2', summary: '缺金额', balance: null),
        privateReimbursement(
          '3',
          summary: '待确认',
          balance: 90000,
          status: FinanceReimbursementStatus.unknown,
        ),
        privateReimbursement('4', summary: '零元', balance: 0),
        privateReimbursement('5', summary: '材料费', balance: 3000),
      ]);
    await pump(tester, service);
    expect(find.textContaining('成功 4 笔'), findsOneWidget);
    expect(find.textContaining('1 笔状态未知'), findsWidgets);
    expect(find.textContaining('1 笔缺少金额'), findsWidgets);
    expect(find.text('报销 ¥80.00'), findsOneWidget);
    expect(find.text('¥80.00'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '缺金额');
    await tester.pumpAndSettle();
    expect(find.text('报销 —'), findsOneWidget);
    expect(find.text('¥0.00'), findsNothing);

    await tester.enterText(find.byType(TextField), '待确认');
    await tester.pumpAndSettle();
    expect(find.text('状态未知'), findsOneWidget);
    expect(find.text('报销 —'), findsOneWidget);
    expect(find.textContaining('成功 0 笔'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '零元');
    await tester.pumpAndSettle();
    expect(find.text('报销 ¥0.00'), findsOneWidget);
  });

  testWidgets('窄屏大字体下月份和两类小计都在页面内', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 900);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final service = Service()
      ..onRefresh = (() async => snapshot([income('1', paid: 1234567)]))
      ..onRefreshPrivate = () async => privateReimbursementSnapshot([
        privateReimbursement('2', balance: 9876543),
      ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(
              size: Size(360, 900),
              textScaler: TextScaler.linear(1.3),
            ),
            child: FinanceView(service: service),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('2026年10月'), findsOneWidget);
    final subtotal = find.text('实发 ¥12,345.67 · 报销 ¥98,765.43');
    expect(tester.getRect(subtotal).right, lessThanOrEqualTo(360));
  });

  testWidgets('报销款先失败且学生收入仍在加载时不提前整页报错，随后仅提示报销失败', (tester) async {
    final pendingIncome = Completer<ReadResult<FinanceIncomes>>();
    final service = Service()
      ..onRefresh = (() => pendingIncome.future)
      ..onRefreshPrivate = () async => throw const UiError(
        code: UbaaErrorCode.networkError,
        title: '网络不可用',
        message: '报销接口暂不可达',
      );

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(body: FinanceView(service: service)),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('财务记录读取失败'), findsNothing);
    expect(find.text('报销接口暂不可达'), findsNothing);

    pendingIncome.complete(snapshot([income('income')]));
    await tester.pumpAndSettle();

    expect(find.text('国家助学金'), findsOneWidget);
    expect(find.textContaining('报销款刷新失败：报销接口暂不可达'), findsOneWidget);
    expect(find.textContaining('当前仅展示学生收入记录'), findsOneWidget);
  });

  testWidgets('报销款先返回空列表且学生收入仍在加载时不闪现暂无记录，收入失败后展示错误态', (tester) async {
    final pendingIncome = Completer<ReadResult<FinanceIncomes>>();
    final service = Service()
      ..onRefresh = (() => pendingIncome.future)
      ..onRefreshPrivate = () async => privateReimbursementSnapshot(const []);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(body: FinanceView(service: service)),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('暂无收入记录'), findsNothing);

    pendingIncome.completeError(
      const UiError(
        code: UbaaErrorCode.networkError,
        title: '网络不可用',
        message: '收入接口不可达',
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('财务记录读取失败'), findsOneWidget);
    expect(find.text('收入接口不可达'), findsOneWidget);
    expect(find.text('暂无收入记录'), findsNothing);
  });

  testWidgets('学生收入失败但报销款成功时保留报销记录、隐藏实发合计并准确提示', (tester) async {
    final service = Service()
      ..onRefresh = (() async => throw const UiError(
        code: UbaaErrorCode.networkError,
        title: '网络不可用',
        message: '收入接口超时',
      ))
      ..onRefreshPrivate = () async =>
          privateReimbursementSnapshot([privateReimbursement('01:PZ:1:')]);

    await pump(tester, service);

    expect(find.text('合成报销'), findsOneWidget);
    expect(find.textContaining('实发合计'), findsNothing);
    expect(find.text('全部报销合计'), findsOneWidget);
    expect(find.textContaining('学生收入刷新失败：收入接口超时'), findsOneWidget);
    expect(find.textContaining('当前仅展示报销款记录'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '不存在的摘要');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的记录'), findsOneWidget);
    expect(find.textContaining('合计'), findsNothing);
  });

  testWidgets('同账号重建服务且先前报销尚未就绪时仍读取报销离线缓存', (tester) async {
    final service = Service()
      ..onRefresh = (() async => snapshot([income('income')]))
      ..onRefreshPrivate = () async => throw const UiError(
        code: UbaaErrorCode.networkError,
        title: '网络不可用',
        message: '首次离线',
      );
    await pump(tester, service, scopeKey: 'same-account');
    expect(find.text('国家助学金'), findsOneWidget);

    final pendingPrivate =
        Completer<ReadResult<FinancePrivateReimbursements>>();
    final rebuilt = Service()
      ..onRefresh = (() async => snapshot([income('income')]))
      ..onCachedPrivate = (() async => privateReimbursementSnapshot([
        privateReimbursement('01:CACHED:1:', summary: '离线报销'),
      ], fromCache: true))
      ..onRefreshPrivate = () => pendingPrivate.future;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(
          body: FinanceView(service: rebuilt, scopeKey: 'same-account'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('离线报销'), findsOneWidget);
    pendingPrivate.complete(privateReimbursementSnapshot(const []));
    await tester.pumpAndSettle();
  });

  testWidgets('同账号重建服务期间保留财务记录与年份选择', (tester) async {
    final records = snapshot([
      income('new'),
      income('old', year: '2025', month: '12', description: '历史合成收入'),
    ]);
    final first = Service()..onRefresh = () async => records;
    await pump(tester, first, scopeKey: 'same-account');
    await tester.tap(find.widgetWithText(ChoiceChip, '2025年'));
    await tester.pumpAndSettle();
    final pending = Completer<ReadResult<FinanceIncomes>>();
    final second = Service()..onRefresh = () => pending.future;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(
          body: FinanceView(service: second, scopeKey: 'same-account'),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('历史合成收入'), findsOneWidget);
    expect(find.text('2025年实发合计'), findsOneWidget);
    pending.complete(records);
    await tester.pumpAndSettle();
    expect(find.text('2025年实发合计'), findsOneWidget);
  });

  test('金额按整数分显示千分位，缺失与零值分开', () {
    expect(financeYuan(123456789), '¥1,234,567.89');
    expect(financeYuan(5), '¥0.05');
    expect(financeYuan(0), '¥0.00');
    expect(financeYuan(-120000), '-¥1,200.00');
    expect(financeYuan(null), '—');
  });

  testWidgets('先显示离线记录再替换为在线结果，按月分组并合计当年实发', (tester) async {
    final online = Completer<ReadResult<FinanceIncomes>>();
    final service = Service()
      ..onCached = (() async => snapshot([income('old')], fromCache: true))
      ..onRefresh = () => online.future;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(body: FinanceView(service: service)),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(find.text('国家助学金'), findsOneWidget);
    expect(find.textContaining('共 1 条，更新于 '), findsOneWidget);
    expect(find.textContaining('（正在更新）'), findsOneWidget);

    online.complete(
      snapshot([
        income(
          'a',
          project: '劳务费',
          description: '助教酬金',
          paid: 80000,
          amount: 100000,
          tax: 20000,
          date: '2026-10-20',
        ),
        income('b', date: '2026-09-15', month: '09'),
        income(
          'c',
          paid: 50000,
          amount: 50000,
          date: '2025-12-15',
          year: '2025',
          month: '12',
        ),
      ]),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('（正在更新）'), findsNothing);
    expect(find.textContaining('离线记录'), findsNothing);
    expect(find.textContaining('共 3 条，更新于 '), findsOneWidget);
    expect(find.text('2026年实发合计'), findsOneWidget);
    expect(find.text('¥1,800.00'), findsOneWidget);
    expect(find.text('10月'), findsOneWidget);
    expect(find.text('9月'), findsOneWidget);
    // 默认显示最近一年，其他年份通过年份选项查看。
    expect(find.text('12月'), findsNothing);

    await tester.tap(find.widgetWithText(ChoiceChip, '2025年'));
    await tester.pumpAndSettle();
    expect(find.text('2025年实发合计'), findsOneWidget);
    expect(find.text('12月'), findsOneWidget);
    expect(find.text('10月'), findsNothing);

    await tester.tap(find.widgetWithText(ChoiceChip, '全部'));
    await tester.pumpAndSettle();
    expect(find.text('全部实发合计'), findsOneWidget);
    expect(find.text('2026年10月'), findsOneWidget);
    expect(find.text('2025年12月'), findsOneWidget);
  });

  testWidgets('搜索按项目和摘要筛选，合计跟随结果', (tester) async {
    final service = Service()
      ..onRefresh = () async => snapshot([
        income(
          'a',
          project: '劳务费',
          description: '助教酬金',
          department: '示例学院',
          projectCode: 'SYNTH-PROJECT-01',
          projectName: '合成项目名称',
          paid: 80000,
        ),
        income('b'),
      ]);
    await pump(tester, service);
    await tester.enterText(find.byType(TextField), '助教');
    await tester.pumpAndSettle();
    expect(find.text('助教酬金'), findsOneWidget);
    expect(find.text('国家助学金'), findsNothing);
    expect(find.text('搜索结果实发合计'), findsOneWidget);
    expect(find.text('¥800.00'), findsWidgets);

    await tester.enterText(find.byType(TextField), '示例学院');
    await tester.pumpAndSettle();
    expect(find.text('助教酬金'), findsOneWidget);
    expect(find.text('国家助学金'), findsNothing);

    await tester.enterText(find.byType(TextField), '不存在');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的记录'), findsOneWidget);
    expect(find.textContaining('合计'), findsNothing);
  });

  testWidgets('详情区分零税额与缺失税率并说明不代表到账', (tester) async {
    final service = Service()
      ..onRefresh = () async => snapshot([
        income(
          'LS001',
          department: '示例学院',
          projectCode: 'SYNTH-PROJECT-01',
          projectName: '合成项目名称',
        ),
      ]);
    await pump(tester, service);
    await tester.tap(find.text('国家助学金'));
    await tester.pumpAndSettle();
    expect(find.text('部门名称'), findsOneWidget);
    expect(find.text('示例学院'), findsOneWidget);
    expect(find.text('项目编号'), findsOneWidget);
    expect(find.text('SYNTH-PROJECT-01'), findsOneWidget);
    expect(find.text('项目名称'), findsOneWidget);
    expect(find.text('合成项目名称'), findsOneWidget);
    expect(find.text('应发金额'), findsOneWidget);
    expect(find.text('¥0.00'), findsOneWidget);
    expect(find.text('税率'), findsOneWidget);
    expect(find.text('—'), findsOneWidget);
    expect(find.text('2026年10月15日'), findsOneWidget);
    expect(find.text('LS001'), findsOneWidget);
    expect(find.textContaining('到账以银行为准'), findsWidgets);
  });

  testWidgets('首次读取失败显示错误并可重试', (tester) async {
    var fail = true;
    final service = Service()
      ..onRefresh = () async {
        if (fail) {
          throw const UiError(
            code: UbaaErrorCode.networkError,
            title: '网络不可用',
            message: '无法连接财务系统',
            issueId: 'UBAA-finance',
          );
        }
        return snapshot([income('a')]);
      };
    await pump(tester, service);
    expect(find.text('无法连接财务系统'), findsOneWidget);
    expect(find.text('错误详情'), findsOneWidget);
    fail = false;
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('国家助学金'), findsOneWidget);
    expect(find.text('无法连接财务系统'), findsNothing);
  });

  testWidgets('刷新失败保留上次记录并提示重试', (tester) async {
    final service = Service()
      ..onCached = (() async => snapshot([income('a')], fromCache: true))
      ..onRefresh = (() async => throw StateError('offline'))
      ..onRefreshPrivate = () async => throw StateError('offline');
    await pump(tester, service);
    expect(find.text('国家助学金'), findsOneWidget);
    expect(find.textContaining('（离线记录）'), findsOneWidget);
    expect(find.textContaining('刷新失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('部分类别刷新失败保留缓存时页脚标注含离线记录', (tester) async {
    final service = Service()
      ..onCached = (() async => snapshot([income('a')], fromCache: true))
      ..onRefresh = (() async => throw StateError('offline'))
      ..onRefreshPrivate = () async =>
          privateReimbursementSnapshot([privateReimbursement('r')]);
    await pump(tester, service);
    expect(find.textContaining('共 2 条，更新于 '), findsOneWidget);
    expect(find.textContaining('（含离线记录）'), findsOneWidget);
  });

  testWidgets('刷新保留已显示记录且进行中不重复读取', (tester) async {
    var online = Completer<ReadResult<FinanceIncomes>>()
      ..complete(snapshot([income('a')]));
    final service = Service()..onRefresh = () => online.future;
    await pump(tester, service);
    online = Completer<ReadResult<FinanceIncomes>>();
    await tester.tap(find.byTooltip('刷新'));
    await tester.pump();
    await tester.tap(find.byTooltip('刷新'), warnIfMissed: false);
    await tester.pump();
    expect(service.refreshes, 2);
    expect(find.text('国家助学金'), findsOneWidget);
    online.complete(snapshot([income('b', description: '刷新后的记录')]));
    await tester.pumpAndSettle();
    expect(find.text('刷新后的记录'), findsOneWidget);
  });

  testWidgets('切换账号后丢弃旧服务迟到的结果', (tester) async {
    final late = Completer<ReadResult<FinanceIncomes>>();
    final first = Service()..onRefresh = () => late.future;
    final second = Service()
      ..onRefresh = () async => snapshot([income('n', description: '新账号记录')]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FinanceView(service: first)),
      ),
    );
    await tester.pump();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: FinanceView(service: second)),
      ),
    );
    await tester.pumpAndSettle();
    late.complete(snapshot([income('o', description: '旧账号记录')]));
    await tester.pumpAndSettle();
    expect(find.text('新账号记录'), findsOneWidget);
    expect(find.text('旧账号记录'), findsNothing);
  });
}
