import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/app/navigation/shell_utility.dart';
import 'package:ubaa_app/src/ui/features/dormitory/view.dart';
import 'package:ubaa_app/src/ui/features/home/shortcuts.dart';
import 'package:ubaa_app/src/ui/shared/loading.dart';

DormitorySnapshot _fixture({
  String room = '250Z',
  List<ElectricityMeter>? meters,
  String? meterNotice,
}) => DormitorySnapshot(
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
          unitPriceCents: 48,
          referenceAmountCents: 5376,
          readingTime: '2026-01-02T00:00:00',
        ),
        ElectricityMeter(
          id: 102,
          meterNo: '*0002',
          kind: MeterKind.lighting,
          address: '测试房间[照明]',
          remainingKwh: 188.5,
          unitPriceCents: 48,
          referenceAmountCents: 9048,
          readingTime: '2026-01-02T00:00:00',
        ),
      ],
  meterNotice: meterNotice,
);

void main() {
  test('dormitoryYuan 格式化正负金额与千分位', () {
    expect(dormitoryYuan(0), '¥0.00');
    expect(dormitoryYuan(5376), '¥53.76');
    expect(dormitoryYuan(100000), '¥1,000.00');
    expect(dormitoryYuan(-50), '-¥0.50');
  });

  testWidgets('宿舍页展示位置、两类电表读数与电表匹配提示', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DormitoryView(
            read: () async => _fixture(meterNotice: '照明电表不唯一，请人工核对'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('测试03公寓 250Z'), findsOneWidget);
    expect(find.text('3号床'), findsOneWidget);
    expect(find.text('空调电表'), findsOneWidget);
    expect(find.text('照明电表'), findsOneWidget);
    expect(find.text('112 度'), findsOneWidget);
    expect(find.text('188.50 度'), findsOneWidget);
    expect(find.text('参考金额 ¥53.76'), findsOneWidget);
    expect(find.text('参考金额 ¥90.48'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('照明电表不唯一，请人工核对'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('照明电表不唯一，请人工核对'), findsOneWidget);
  });

  testWidgets('单表失败时显示宿舍、成功读数和具体提示', (tester) async {
    const notice = '照明电表读取失败，请稍后刷新';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DormitoryView(
            read: () async => _fixture(
              meters: [_fixture().meters.first],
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
  });

  testWidgets('连接中显示加载占位，连上后自动读取；同号重连保留上次读数', (tester) async {
    var calls = 0;
    Future<DormitorySnapshot> read() async {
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
    Future<DormitorySnapshot> read() async {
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
    final oldRead = Completer<DormitorySnapshot>();
    final newRead = Completer<DormitorySnapshot>();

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
}
