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

FinanceSnapshot snapshot(
  List<FinanceIncome> entries, {
  bool fromCache = false,
  String? saveError,
}) => FinanceSnapshot(
  entries: entries,
  total: entries.length,
  route: ConnectionMode.direct,
  fetchedAt: DateTime.utc(2026, 11, 8, 14, 30),
  fromCache: fromCache,
  savedForOffline: !fromCache && saveError == null,
  saveError: saveError,
);

FinancePrivateReimbursement privateReimbursement(
  String id, {
  String? summary = '合成报销',
  String? voucherNumber = 'PZ-001',
  int? balance = 50000,
  String? date = '2026-10-20',
}) => FinancePrivateReimbursement(
  id: id,
  voucherDate: date,
  voucherNumber: voucherNumber,
  summary: summary,
  balanceCents: balance,
  counterparty: '合成单位',
  counterpartyBank: '合成银行',
);

FinancePrivateReimbursementSnapshot privateReimbursementSnapshot(
  List<FinancePrivateReimbursement> entries,
) => FinancePrivateReimbursementSnapshot(
  entries: entries,
  total: entries.length,
  route: ConnectionMode.direct,
  fetchedAt: DateTime.utc(2026, 11, 8, 14, 30),
  fromCache: false,
  savedForOffline: true,
);

class Service implements FinanceService {
  Future<FinanceSnapshot?> Function()? onCached;
  Future<FinanceSnapshot> Function()? onRefresh;
  int refreshes = 0;
  @override
  Future<FinanceSnapshot?> cached() => onCached?.call() ?? Future.value(null);
  @override
  Future<FinanceSnapshot> refresh() {
    refreshes++;
    return onRefresh?.call() ?? Future.value(snapshot(const []));
  }
}

class PrivateReimbursementService
    implements FinancePrivateReimbursementService {
  Future<FinancePrivateReimbursementSnapshot?> Function()? onCached;
  Future<FinancePrivateReimbursementSnapshot> Function()? onRefresh;
  @override
  Future<FinancePrivateReimbursementSnapshot?> cached() =>
      onCached?.call() ?? Future.value(null);
  @override
  Future<FinancePrivateReimbursementSnapshot> refresh() =>
      onRefresh?.call() ?? Future.value(privateReimbursementSnapshot(const []));
}

Future<void> pump(
  WidgetTester tester,
  FinanceService? service, {
  Object? scopeKey,
  FinancePrivateReimbursementService? privateService,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(platform: TargetPlatform.macOS),
      home: Scaffold(
        body: FinanceView(
          service: service,
          privateReimbursementService: privateService,
          scopeKey: scopeKey,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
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

  testWidgets('报销款对私混入同一收入时间流，余额不计入实发合计', (tester) async {
    tester.view.physicalSize = const Size(900, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final service = Service()
      ..onRefresh = () async =>
          snapshot([income('income', paid: 10000, amount: 10000)]);
    final privateService = PrivateReimbursementService()
      ..onRefresh = () async =>
          privateReimbursementSnapshot([privateReimbursement('private')]);

    await pump(tester, service, privateService: privateService);

    expect(find.text('10月'), findsOneWidget);
    expect(find.text('国家助学金'), findsOneWidget);
    expect(find.text('合成报销'), findsOneWidget);
    expect(find.text('余额'), findsOneWidget);
    expect(find.text('¥500.00'), findsOneWidget);
    expect(find.text('2026年实发合计'), findsOneWidget);
    expect(find.text('¥100.00'), findsWidgets);
    expect(find.text('¥600.00'), findsNothing);
    expect(find.textContaining('报销款对私 1 笔（余额不计入）'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('合成报销')).dy,
      lessThan(tester.getTopLeft(find.text('国家助学金')).dy),
    );
    expect(find.textContaining('仅查询当年记录'), findsOneWidget);
  });

  testWidgets('报销款对私先失败且学生收入仍在加载时不提前整页报错，随后仅提示报销失败', (tester) async {
    final pendingIncome = Completer<FinanceSnapshot>();
    final service = Service()..onRefresh = () => pendingIncome.future;
    final privateService = PrivateReimbursementService()
      ..onRefresh = () async => throw const UiError(
        code: UbaaErrorCode.networkError,
        title: '网络不可用',
        message: '报销接口暂不可达',
      );

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(
          body: FinanceView(
            service: service,
            privateReimbursementService: privateService,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('财务记录读取失败'), findsNothing);
    expect(find.text('报销接口暂不可达'), findsNothing);

    pendingIncome.complete(snapshot([income('income')]));
    await tester.pumpAndSettle();

    expect(find.text('国家助学金'), findsOneWidget);
    expect(find.textContaining('报销款对私刷新失败：报销接口暂不可达'), findsOneWidget);
    expect(find.textContaining('当前仅展示学生收入记录'), findsOneWidget);
  });

  testWidgets('报销款对私先返回空列表且学生收入仍在加载时不闪现暂无记录，收入失败后展示错误态', (tester) async {
    final pendingIncome = Completer<FinanceSnapshot>();
    final service = Service()..onRefresh = () => pendingIncome.future;
    final privateService = PrivateReimbursementService()
      ..onRefresh = () async => privateReimbursementSnapshot(const []);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(
          body: FinanceView(
            service: service,
            privateReimbursementService: privateService,
          ),
        ),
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

  testWidgets('学生收入失败但报销款对私成功时保留报销记录、隐藏实发合计并准确提示', (tester) async {
    final service = Service()
      ..onRefresh = () async => throw const UiError(
        code: UbaaErrorCode.networkError,
        title: '网络不可用',
        message: '收入接口超时',
      );
    final privateService = PrivateReimbursementService()
      ..onRefresh = () async =>
          privateReimbursementSnapshot([privateReimbursement('private')]);

    await pump(tester, service, privateService: privateService);

    expect(find.text('合成报销'), findsOneWidget);
    expect(find.textContaining('实发合计'), findsNothing);
    expect(find.textContaining('学生收入刷新失败：收入接口超时'), findsOneWidget);
    expect(find.textContaining('当前仅展示报销款对私记录'), findsOneWidget);
  });

  testWidgets('同账号后续补接报销服务时仍读取其离线缓存', (tester) async {
    final service = Service()
      ..onRefresh = () async => snapshot([income('income')]);
    await pump(tester, service, scopeKey: 'same-account');
    expect(find.text('国家助学金'), findsOneWidget);

    final pendingPrivate = Completer<FinancePrivateReimbursementSnapshot>();
    final privateService = PrivateReimbursementService()
      ..onCached = (() async => FinancePrivateReimbursementSnapshot(
        entries: [privateReimbursement('cached-private', summary: '离线报销')],
        total: 1,
        route: ConnectionMode.direct,
        fetchedAt: DateTime.utc(2026, 11, 8, 14, 30),
        fromCache: true,
        savedForOffline: true,
      ))
      ..onRefresh = () => pendingPrivate.future;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(
          body: FinanceView(
            service: service,
            privateReimbursementService: privateService,
            scopeKey: 'same-account',
          ),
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
    final pending = Completer<FinanceSnapshot>();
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
    final online = Completer<FinanceSnapshot>();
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
    expect(find.textContaining('离线记录'), findsOneWidget);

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
    expect(find.textContaining('离线记录'), findsNothing);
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
      ..onRefresh = () async => throw StateError('offline');
    await pump(tester, service);
    expect(find.text('国家助学金'), findsOneWidget);
    expect(find.textContaining('刷新失败'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
  });

  testWidgets('刷新保留已显示记录且进行中不重复读取', (tester) async {
    var online = Completer<FinanceSnapshot>()
      ..complete(snapshot([income('a')]));
    final service = Service()..onRefresh = () => online.future;
    await pump(tester, service);
    online = Completer<FinanceSnapshot>();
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
    final late = Completer<FinanceSnapshot>();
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
