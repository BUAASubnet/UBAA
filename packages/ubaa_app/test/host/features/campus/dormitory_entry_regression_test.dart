import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../../support/host_harness.dart';

const _account = 'c1b2c3d4e5f678901234567890abcdef';

final class _DormitoryClient extends FakeBridgeSessionClient {
  _DormitoryClient() : super(accountId: _account);
  final completer = Completer<ReadResult<DormitorySnapshot>>();
  int reads = 0;

  @override
  Future<ReadResult<DormitorySnapshot>> fetchDormitorySnapshot() {
    reads++;
    return completer.future;
  }
}

void main() {
  testWidgets('校园页经正式宿主打开宿舍查询，记录遥测并展示宿舍与电表读数', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 1200);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final telemetry = MockTelemetryClient();
    final client = _DormitoryClient()..savedSession = true;
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        telemetry: telemetry,
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(id: _account, username: '合成账号'),
        ),
        initialDestination: UiDestination.campus,
      ),
    );
    await tester.pumpAndSettle();
    expect(client.reads, 0);

    await tester.ensureVisible(find.text('宿舍查询'));
    await tester.tap(find.text('宿舍查询'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(client.reads, 1);

    client.completer.complete(
      const ReadResult(
        resolvedRoute: ConnectionMode.direct,
        data: DormitorySnapshot(
          dormitory: DormitoryInfo(
            campus: '沙河校区',
            area: '西区',
            building: '测试03公寓',
            floor: '2层',
            room: '250Z',
            bed: '3号床',
            bedCode: 'fixture-bed-code',
          ),
          meters: [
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
          ],
          meterNotice: null,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('测试03公寓 250Z'), findsOneWidget);
    expect(find.text('112 度'), findsOneWidget);
    expect(find.text('参考金额 ¥53.76'), findsOneWidget);
    expect(
      telemetry.records.any(
        (event) =>
            event.name == TelemetryEvents.featureOpened &&
            event.properties['feature'] == 'dormitory',
      ),
      isTrue,
    );

    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('宿舍查询'), findsOneWidget);
    expect(find.text('测试03公寓 250Z'), findsNothing);
  });

  testWidgets('电表匹配不唯一时自动记入本地诊断并在提示卡提供错误详情', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 1200);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    final diagnostics = LocalDiagnostics();
    final client = _DormitoryClient()..savedSession = true;
    await tester.pumpWidget(
      buildTestHost(
        backend: FakeBridgeAdapter(
          openClientFactory: () => client,
          accountClientFactory: (_, _) => client,
        ),
        startupDiagnostics: diagnostics,
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(id: _account, username: '合成账号'),
        ),
        initialDestination: UiDestination.campus,
      ),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('宿舍查询'));
    await tester.tap(find.text('宿舍查询'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    final meterError = const UiErrorMapper().fromCore(
      CoreErrorPayload(
        code: UbaaErrorCode.upstreamChanged,
        kind: UbaaErrorKind.upstream,
        retryable: false,
        resolvedRoute: ConnectionMode.direct,
        diagnostic: ErrorDiagnostic.parse(
          '{"source":"crates/ubaa_core/src/features/dormitory/parser.rs:300","stage":"meter_match","reason":"both_meters_ambiguous"}',
        ),
      ),
    );
    client.completer.complete(
      ReadResult(
        data: const DormitorySnapshot(
          dormitory: DormitoryInfo(
            campus: '沙河校区',
            area: '西区',
            building: '测试03公寓',
            floor: '2层',
            room: '250Z',
            bed: '3号床',
            bedCode: 'fixture-bed-code',
          ),
          meters: [],
          meterNotice: '空调电表不唯一，请人工核对；照明电表不唯一，请人工核对',
        ),
        partialError: meterError,
        resolvedRoute: ConnectionMode.direct,
      ),
    );
    await tester.pumpAndSettle();

    expect(diagnostics.records.length, 1);
    final record = diagnostics.records.single;
    expect(record.operation, DiagnosticOperation.dormitoryRead);
    expect(record.code, UbaaErrorCode.upstreamChanged);
    expect(record.route, ConnectionMode.direct);
    expect(record.diagnostic?.stage, 'meter_match');
    expect(record.diagnostic?.reason, 'both_meters_ambiguous');

    expect(find.text('空调电表不唯一，请人工核对；照明电表不唯一，请人工核对'), findsOneWidget);
    expect(find.text('错误详情'), findsOneWidget);
    await tester.tap(find.text('错误详情'));
    await tester.pumpAndSettle();

    expect(find.text('错误编号：${record.issueId}'), findsOneWidget);
    expect(find.text('空调和照明电表均不唯一，请人工核对，可通过完整诊断反馈本次问题'), findsOneWidget);
    await tester.tap(find.text('技术信息'));
    await tester.pumpAndSettle();
    expect(find.text('阶段：meter_match'), findsOneWidget);
    expect(find.text('原因：both_meters_ambiguous'), findsOneWidget);
  });
}
