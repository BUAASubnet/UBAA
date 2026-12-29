import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/store/resource_keys.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/app/navigation/shell_utility.dart';
import 'package:ubaa_app/src/ui/common/error_card.dart' show UiDiagnosticsScope;
import 'package:ubaa_app/src/ui/shared/text.dart' show uiFormatYuanCents;
import 'package:ubaa_app/src/ui/features/dormitory/view.dart';
import 'package:ubaa_app/src/ui/features/home/shortcuts.dart';
import 'package:ubaa_app/src/ui/shared/loading.dart';
import 'package:ubaa_app/src/ui/theme.dart';

ReadResult<DormitorySnapshot> _fixture({
  String room = '250Z',
  List<ElectricityMeter>? meters,
  String? meterNotice,
  UiError? meterError,
}) => ReadResult(
  data: DormitorySnapshot(
    dormitory: DormitoryInfo(
      campus: '测试校区',
      area: '测试东区',
      building: '测试03公寓',
      floor: '2层',
      room: room,
      bed: '3号床',
      bedCode: 'fixture-bed-code',
    ),
    meters:
        meters ??
        const [
          ElectricityMeter(
            id: 101,
            meterNo: '*0001',
            kind: MeterKind.airConditioning,
            address: '测试房间[空调]',
            remainingKwh: 112,
            unitPriceTenThousandths: 4800,
            referenceAmountCents: 5376,
            readingTime: '2026-01-02T00:00:00',
          ),
          ElectricityMeter(
            id: 102,
            meterNo: '*0002',
            kind: MeterKind.lighting,
            address: '测试房间[照明]',
            remainingKwh: 100,
            unitPriceTenThousandths: 4883,
            referenceAmountCents: 4883,
            readingTime: '2026-01-02T00:00:00',
          ),
        ],
    meterNotice: meterNotice,
  ),
  partialError: meterError,
  resolvedRoute: ConnectionMode.direct,
);

void main() {
  test('uiFormatYuanCents 格式化正负金额与千分位', () {
    expect(uiFormatYuanCents(0), '¥0.00');
    expect(uiFormatYuanCents(5376), '¥53.76');
    expect(uiFormatYuanCents(100000), '¥1,000.00');
    expect(uiFormatYuanCents(-50), '-¥0.50');
  });

  testWidgets('宿舍页展示位置、两类电表及估算金额所用的四位小数电价', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: DormitoryView(read: () async => _fixture())),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('测试03公寓 250Z'), findsOneWidget);
    expect(find.text('3号床'), findsOneWidget);
    expect(find.text('空调电表'), findsOneWidget);
    expect(find.text('照明电表'), findsOneWidget);
    expect(find.text('112 度'), findsOneWidget);
    expect(find.text('100 度'), findsOneWidget);
    expect(find.text('参考金额 ¥53.76'), findsOneWidget);
    expect(find.text('参考金额 ¥48.83'), findsOneWidget);
    expect(find.text('¥0.48 / 度'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('¥0.4883 / 度'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('¥0.4883 / 度'), findsOneWidget);
  });

  testWidgets('单表失败时显示宿舍、成功读数和具体提示', (tester) async {
    const notice = '照明电表读取失败，请稍后刷新';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DormitoryView(
            read: () async => _fixture(
              meters: [_fixture().data.meters.first],
              meterNotice: notice,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('测试03公寓 250Z'), findsOneWidget);
    expect(find.text('112 度'), findsOneWidget);
    expect(find.text('照明电表'), findsNothing);
    await tester.scrollUntilVisible(
      find.text(notice),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text(notice), findsOneWidget);
    expect(find.text('错误详情'), findsNothing);
  });

  testWidgets('电表提示附带诊断编号时展示错误详情入口并可打开详情', (tester) async {
    const notice = '空调电表不唯一，请人工核对；照明电表不唯一，请人工核对';
    const meterError = UiError(
      code: UbaaErrorCode.upstreamChanged,
      title: '电表匹配不唯一',
      message: '空调和照明电表均不唯一，请人工核对，可通过完整诊断反馈本次问题',
      issueId: 'UBAA-test-dorm-1',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DormitoryView(
            read: () async => _fixture(
              meters: const [],
              meterNotice: notice,
              meterError: meterError,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(notice), findsOneWidget);
    expect(find.text('错误详情'), findsOneWidget);
    expect(find.textContaining('更多宿舍区等待适配中'), findsNothing);
    await tester.tap(find.text('错误详情'));
    await tester.pumpAndSettle();
    expect(find.text('错误编号：UBAA-test-dorm-1'), findsOneWidget);
  });

  testWidgets('未找到电表时说明已覆盖宿舍区并提供 GitHub 贡献入口', (tester) async {
    const notice = '未找到空调电表；未找到照明电表';
    final meterError = UiError(
      code: UbaaErrorCode.upstreamChanged,
      title: '未找到房间电表',
      message: '当前宿舍可能尚未纳入已适配的电表目录；如确认属于已覆盖楼栋，可通过完整诊断反馈本次问题',
      issueId: 'UBAA-test-dorm-2',
      diagnostic: ErrorDiagnostic.parse(
        '{"source":"crates/ubaa_core/src/features/dormitory/parser.rs:508","stage":"meter_match","reason":"both_meters_not_found"}',
      ),
    );
    AppLink? opened;
    await tester.pumpWidget(
      UiDiagnosticsScope(
        openAppLink: (link) async {
          opened = link;
          return true;
        },
        child: MaterialApp(
          home: Scaffold(
            body: DormitoryView(
              read: () async => _fixture(
                meters: const [],
                meterNotice: notice,
                meterError: meterError,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(notice), findsOneWidget);
    expect(find.textContaining('当前电费查询仅覆盖：'), findsOneWidget);
    expect(find.textContaining('沙河校区：1～4 号公寓'), findsOneWidget);
    expect(
      find.textContaining('学院路校区：南区 1 / 3 / 5～11 / 20 / 21 号楼，北区 12 / 16 号楼'),
      findsOneWidget,
    );
    expect(find.text('更多宿舍区等待适配中，您也可以提交 PR 贡献。'), findsOneWidget);
    expect(find.text('错误详情'), findsOneWidget);
    expect(find.text('前往 GitHub 贡献'), findsOneWidget);

    await tester.tap(find.text('前往 GitHub 贡献'));
    await tester.pumpAndSettle();
    expect(opened, AppLink.project);
  });

  testWidgets('连接中显示加载占位，连上后自动读取；同号重连保留上次读数', (tester) async {
    var calls = 0;
    Future<ReadResult<DormitorySnapshot>> read() async {
      calls++;
      return _fixture(room: calls == 1 ? '250Z' : '251Z');
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DormitoryView(
            scopeKey: 'account-a',
            connecting: true,
            read: read,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(calls, 0);
    expect(find.byType(LoadingPlaceholder), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DormitoryView(
            scopeKey: 'account-a',
            connecting: false,
            read: read,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('测试03公寓 250Z'), findsOneWidget);

    // 同号短暂重连期间保留上次展示的数据。
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DormitoryView(
            scopeKey: 'account-a',
            connecting: true,
            read: read,
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('测试03公寓 250Z'), findsOneWidget);
  });

  testWidgets('首次失败支持重试；已有数据时刷新失败保留旧值并行内提示', (tester) async {
    var step = 0;
    Future<ReadResult<DormitorySnapshot>> read() async {
      step++;
      if (step == 1 || step == 3) {
        throw const UiError(
          code: UbaaErrorCode.networkError,
          title: '网络异常',
          message: '宿舍接口暂时不可达',
        );
      }
      return _fixture();
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DormitoryView(scopeKey: 'account-a', read: read),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('网络异常'), findsOneWidget);
    expect(find.text('宿舍接口暂时不可达'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(find.text('测试03公寓 250Z'), findsOneWidget);

    // 触发第二次刷新失败，旧读数保持可见。
    final refreshButton = find.byTooltip('刷新');
    if (refreshButton.evaluate().isNotEmpty) {
      await tester.tap(refreshButton);
    } else {
      await tester.drag(find.byType(ListView), const Offset(0, 300));
    }
    await tester.pumpAndSettle();
    expect(find.text('测试03公寓 250Z'), findsOneWidget);
    expect(find.textContaining('宿舍接口暂时不可达'), findsOneWidget);
  });

  testWidgets('切换账号立即清空旧宿舍数据并丢弃旧账号迟到响应', (tester) async {
    final oldRead = Completer<ReadResult<DormitorySnapshot>>();
    final newRead = Completer<ReadResult<DormitorySnapshot>>();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DormitoryView(
            scopeKey: 'account-a',
            read: () => oldRead.future,
          ),
        ),
      ),
    );
    await tester.pump();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DormitoryView(
            scopeKey: 'account-b',
            read: () => newRead.future,
          ),
        ),
      ),
    );
    await tester.pump();

    oldRead.complete(_fixture(room: 'OLD-101'));
    await tester.pump();
    expect(find.textContaining('OLD-101'), findsNothing);

    newRead.complete(_fixture(room: 'NEW-202'));
    await tester.pumpAndSettle();
    expect(find.text('测试03公寓 NEW-202'), findsOneWidget);
    expect(find.textContaining('OLD-101'), findsNothing);
  });

  testWidgets('使用应用主题时各卡片保持间距，宽屏并排展示两块电表', (tester) async {
    const notice = '照明电表读数可能存在延迟';

    // 窄屏：宿舍、空调、照明与提示卡片纵向排布，相邻卡片均有间距。
    tester.view.physicalSize = const Size(420, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: Scaffold(
          body: DormitoryView(read: () async => _fixture(meterNotice: notice)),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final dormCard = find.ancestor(
      of: find.text('测试03公寓 250Z'),
      matching: find.byType(Card),
    );
    final acCard = find.ancestor(
      of: find.text('空调电表'),
      matching: find.byType(Card),
    );
    final lightCard = find.ancestor(
      of: find.text('照明电表'),
      matching: find.byType(Card),
    );
    final noticeCard = find.ancestor(
      of: find.text(notice),
      matching: find.byType(Card),
    );

    final dormRect = tester.getRect(dormCard);
    final acRect = tester.getRect(acCard);
    final lightRect = tester.getRect(lightCard);
    final noticeRect = tester.getRect(noticeCard);

    expect(acRect.top - dormRect.bottom, greaterThanOrEqualTo(12));
    expect(lightRect.top - acRect.bottom, greaterThanOrEqualTo(12));
    expect(noticeRect.top - lightRect.bottom, greaterThanOrEqualTo(12));

    // 手机竖屏下卡片内短字段采用双列排布，长编码单独占整行。
    final bedLabel = tester.getRect(find.text('床位'));
    final floorLabel = tester.getRect(find.text('楼层'));
    final bedCodeLabel = tester.getRect(find.text('床位编码'));
    expect(bedLabel.top, floorLabel.top);
    expect(floorLabel.left, greaterThan(bedLabel.right));
    expect(bedCodeLabel.top, greaterThan(bedLabel.bottom));

    final acMeterId = tester.getRect(
      find.descendant(of: acCard, matching: find.text('电表 ID')),
    );
    final acMeterNo = tester.getRect(
      find.descendant(of: acCard, matching: find.text('电表号')),
    );
    final acPrice = tester.getRect(
      find.descendant(of: acCard, matching: find.text('电价')),
    );
    final acTime = tester.getRect(
      find.descendant(of: acCard, matching: find.text('读数时间')),
    );
    expect(acMeterId.top, acMeterNo.top);
    expect(acMeterNo.left, greaterThan(acMeterId.right));
    expect(acPrice.top, acTime.top);
    expect(acTime.left, greaterThan(acPrice.right));
    expect(acPrice.top, greaterThan(acMeterId.bottom));

    // 宽屏：两块电表并排展示且保留水平间距。
    tester.view.physicalSize = const Size(900, 1000);
    await tester.pumpAndSettle();

    final wideDormRect = tester.getRect(dormCard);
    final wideAcRect = tester.getRect(acCard);
    final wideLightRect = tester.getRect(lightCard);
    final wideNoticeRect = tester.getRect(noticeCard);

    expect(wideAcRect.top - wideDormRect.bottom, greaterThanOrEqualTo(12));
    expect(wideAcRect.top, wideLightRect.top);
    expect(wideLightRect.left - wideAcRect.right, greaterThanOrEqualTo(12));
    expect(wideNoticeRect.top - wideAcRect.bottom, greaterThanOrEqualTo(12));
  });

  test('首页快捷入口包含宿舍查询并分发 ShellUtility.dormitory', () {
    ShellUtility? opened;
    final items = buildHomeShortcutOptions(
      scope: initialAccountScope,
      onFeatureTap: (_) {},
      onOpenUtility: (utility) => opened = utility,
      hasDormitory: true,
    );
    final dorm = items.singleWhere((item) => item.id == 'dormitory');
    dorm.onTap();
    expect(opened, ShellUtility.dormitory);
  });

  testWidgets('绑定槽位时重开直接展示新鲜缓存，过期时保留卡片静默重验', (tester) async {
    var now = DateTime(2026, 12, 29, 10);
    final store = ResourceStore(now: () => now);
    addTearDown(store.dispose);
    final slot = store.dynamicSlot<ReadResult<DormitorySnapshot>>(
      const DormitoryKey(),
    );
    var calls = 0;
    final pending = Completer<ReadResult<DormitorySnapshot>>();
    Future<ReadResult<DormitorySnapshot>> read() {
      calls++;
      return calls == 1
          ? Future.value(_fixture(room: 'CACHED'))
          : pending.future;
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DormitoryView(read: read, slot: slot, store: store),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('测试03公寓 CACHED'), findsOneWidget);
    expect(calls, 1);

    // 有效期内重开直接命中缓存，零重复请求。
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DormitoryView(read: read, slot: slot, store: store),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('测试03公寓 CACHED'), findsOneWidget);
    expect(calls, 1);

    // 过期后重开保留旧卡片并后台静默重验。
    now = now.add(const Duration(minutes: 6));
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DormitoryView(read: read, slot: slot, store: store),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('测试03公寓 CACHED'), findsOneWidget);
    expect(find.byType(LoadingPlaceholder), findsNothing);
    expect(calls, 2);

    pending.complete(_fixture(room: 'FRESH'));
    await tester.pumpAndSettle();
    expect(find.text('测试03公寓 FRESH'), findsOneWidget);
  });
}
