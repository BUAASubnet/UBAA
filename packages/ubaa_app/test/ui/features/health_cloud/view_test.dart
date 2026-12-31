import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_app/src/host/coordinators/telemetry_recorder.dart';
import 'package:ubaa_app/src/store/resource_store.dart';
import 'package:ubaa_app/src/ui/common/error_card.dart';
import 'package:ubaa_app/src/ui/features/health_cloud/mascot.dart';
import 'package:ubaa_app/src/ui/features/health_cloud/switches.dart';
import 'package:ubaa_app/src/ui/features/health_cloud/view.dart';
import 'package:ubaa_app/src/ui/theme.dart';

const latest = HealthCloudYear(year: 2026, key: '2026-2027_1');
const earlier = HealthCloudYear(year: 2025, key: '2025-2026_1');

ReadResult<HealthCloudPage> page(HealthCloudYear year, double weight) =>
    ReadResult(
      data: HealthCloudPage(
        years: const [latest, earlier],
        selectedYear: year.key,
        report: HealthCloudReport(
          weightKg: weight,
          events: const [
            HealthCloudEvent(name: '800米跑', result: '4′18″', score: 64),
            HealthCloudEvent(name: '50米跑', result: '8秒', score: 70),
            HealthCloudEvent(name: '立定跳远'),
            HealthCloudEvent(
              name: '仰卧起坐',
              result: '0次',
              score: 0,
              grade: '不及格',
            ),
          ],
        ),
      ),
      resolvedRoute: ConnectionMode.direct,
    );

Future<void> mount(WidgetTester tester, ReadHealthCloud read) =>
    tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: HealthCloudView(read: read)),
      ),
    );

void main() {
  testWidgets('体重的任意一端都能围绕中心对称伸缩', (tester) async {
    await mount(tester, (_) async => page(latest, 68));
    await tester.pumpAndSettle();
    final weight = find.byType(RangeSlider).first;
    final mascot = find.byType(HealthCloudMascot);
    final originalWidth = tester.widget<HealthCloudMascot>(mascot).widthScale;
    final initial = tester.widget<RangeSlider>(weight);
    initial.onChanged!(
      RangeValues(initial.values.start - .08, initial.values.end),
    );
    await tester.pump();
    final wider = tester.widget<RangeSlider>(weight);
    expect(wider.values.start + wider.values.end, closeTo(1, .0001));
    expect(wider.values.end, greaterThan(initial.values.end));
    expect(
      tester.widget<HealthCloudMascot>(mascot).widthScale,
      greaterThan(originalWidth),
    );

    wider.onChanged!(RangeValues(wider.values.start, wider.values.end - .11));
    await tester.pump();
    final narrower = tester.widget<RangeSlider>(weight);
    expect(narrower.values.start + narrower.values.end, closeTo(1, .0001));
    expect(narrower.values.end, lessThan(initial.values.end));
  });

  testWidgets('切换类别复用成绩，手动刷新重新读取，临时滑杆值不会覆盖成绩', (tester) async {
    final calls = <String?>[];
    await mount(tester, (year) async {
      calls.add(year);
      return page(latest, 68);
    });
    await tester.pumpAndSettle();
    final weight = find.byType(RangeSlider).first;
    expect(find.text('体重 · 68 kg'), findsOneWidget);
    final slider = tester.widget<RangeSlider>(weight);
    slider.onChanged!(
      RangeValues(slider.values.start - .04, slider.values.end),
    );
    await tester.pump();
    expect(find.text('体重 · 68 kg'), findsNothing);

    await tester.tap(find.byTooltip('运动成绩'));
    await tester.pumpAndSettle();
    expect(find.text('800米跑'), findsOneWidget);
    expect(find.text('4′18″'), findsOneWidget);
    expect(find.text('缺'), findsOneWidget);
    expect(find.text('—'), findsOneWidget);
    expect(find.text('0'), findsOneWidget);
    expect(find.text('0次'), findsOneWidget);
    final longTitle = tester.getTopLeft(find.text('800米跑'));
    final longScore = tester.getTopLeft(find.text('64'));
    expect(longScore.dx, greaterThan(longTitle.dx));
    expect(longScore.dy, lessThan(tester.getTopLeft(find.text('4′18″')).dy));
    await tester.tap(find.byTooltip('身体指标'));
    await tester.pumpAndSettle();
    expect(find.text('体重 · 68 kg'), findsOneWidget);
    expect(calls, [null]);
    await tester.tap(find.byTooltip('刷新体测成绩'));
    await tester.pumpAndSettle();
    expect(calls, [null, latest.key]);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('连续选年份时不接受迟到的成绩', (tester) async {
    final yearRequest = Completer<ReadResult<HealthCloudPage>>();
    await mount(tester, (year) {
      return switch (year) {
        null => Future.value(page(latest, 68)),
        '2026-2027_1' => Future.value(page(latest, 69)),
        _ => yearRequest.future,
      };
    });
    await tester.pumpAndSettle();
    await tester.tap(find.text('2025'));
    await tester.pump();
    expect(find.text('体重 · 68 kg'), findsOneWidget);
    await tester.tap(find.text('2026'));
    await tester.pumpAndSettle();
    yearRequest.complete(page(earlier, 81));
    await tester.pumpAndSettle();
    expect(find.text('体重 · 69 kg'), findsOneWidget);
    expect(find.text('体重 · 81 kg'), findsNothing);
  });

  testWidgets('深色模式下 HealthCloudSwitch 选中滑块亮于轨道且不倒置', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.dark(),
        home: Scaffold(
          body: Center(
            child: HealthCloudSwitch(
              items: const [('2026', Text('2026')), ('2025', Text('2025'))],
              selected: 0,
              onSelected: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final switchFinder = find.byType(HealthCloudSwitch);
    final trackMaterial = tester.widget<Material>(
      find.descendant(of: switchFinder, matching: find.byType(Material)).first,
    );
    final thumbBox = tester.widget<DecoratedBox>(
      find
          .descendant(of: switchFinder, matching: find.byType(DecoratedBox))
          .first,
    );
    final thumbColor = (thumbBox.decoration as BoxDecoration).color!;
    expect(
      thumbColor.computeLuminance(),
      greaterThan(trackMaterial.color!.computeLuminance()),
    );
  });

  testWidgets('绑定 ResourceStore 后切换年份与重开命中缓存且不闪空', (tester) async {
    final store = ResourceStore();
    addTearDown(store.dispose);
    final calls = <String?>[];
    Future<ReadResult<HealthCloudPage>> read(String? year) async {
      calls.add(year);
      return year == earlier.key ? page(earlier, 64) : page(latest, 68);
    }

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HealthCloudView(read: read, store: store, scopeKey: 'acct-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('体重 · 68 kg'), findsOneWidget);
    expect(calls, [null]);

    await tester.tap(find.text('2025'));
    await tester.pumpAndSettle();
    expect(find.text('体重 · 64 kg'), findsOneWidget);
    expect(calls, [null, earlier.key]);

    await tester.tap(find.text('2026'));
    await tester.pump();
    expect(find.text('体重 · 68 kg'), findsOneWidget);
    expect(calls, [null, earlier.key]);

    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HealthCloudView(read: read, store: store, scopeKey: 'acct-1'),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('体重 · 68 kg'), findsOneWidget);
    expect(calls, [null, earlier.key]);
  });

  testWidgets('命中新鲜年份缓存时会作废在途的其他年份请求', (tester) async {
    final store = ResourceStore();
    addTearDown(store.dispose);
    final pendingEarlier = Completer<ReadResult<HealthCloudPage>>();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: HealthCloudView(
            store: store,
            scopeKey: 'acct-1',
            read: (year) => year == earlier.key
                ? pendingEarlier.future
                : Future.value(page(latest, 68)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('体重 · 68 kg'), findsOneWidget);

    // 2026 -> 2025 (在途) -> 2026 (新鲜缓存命中)
    await tester.tap(find.text('2025'));
    await tester.pump();
    await tester.tap(find.text('2026'));
    await tester.pump();
    expect(find.text('体重 · 68 kg'), findsOneWidget);

    pendingEarlier.complete(page(earlier, 99));
    await tester.pumpAndSettle();
    expect(find.text('体重 · 68 kg'), findsOneWidget);
    expect(find.text('体重 · 99 kg'), findsNothing);
  });

  testWidgets('手动刷新当年后重开优先展示 yearSlot 新数据而非旧 nullSlot 数据', (tester) async {
    final store = ResourceStore();
    addTearDown(store.dispose);
    var latestWeight = 68.0;
    Future<ReadResult<HealthCloudPage>> read(String? year) async =>
        page(latest, latestWeight);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(
          body: HealthCloudView(read: read, store: store, scopeKey: 'acct-1'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('体重 · 68 kg'), findsOneWidget);

    latestWeight = 75.0;
    await tester.tap(find.byTooltip('刷新体测成绩'));
    await tester.pumpAndSettle();
    expect(find.text('体重 · 75 kg'), findsOneWidget);

    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.macOS),
        home: Scaffold(
          body: HealthCloudView(read: read, store: store, scopeKey: 'acct-1'),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('体重 · 75 kg'), findsOneWidget);
    expect(find.text('体重 · 68 kg'), findsNothing);
  });

  testWidgets('健康云页面渲染解析失败与网络失败错误卡时零遥测上报', (tester) async {
    final log = LocalDiagnostics();
    final sink = MockTelemetryClient();
    final recorder = HostTelemetryRecorder(log)..connect(sink);

    for (final error in [
      UiError(
        code: UbaaErrorCode.parseError,
        kind: UbaaErrorKind.parse,
        title: '解析失败',
        message: '数据格式异常',
        diagnostic: ErrorDiagnostic.parse(
          '{"source":"crates/ubaa_core/src/features/health_cloud/parser.rs:12"}',
        ),
      ),
      log.record(
        operation: DiagnosticOperation.healthCloudRead,
        error: const UiError(
          code: UbaaErrorCode.networkError,
          kind: UbaaErrorKind.network,
          retryable: true,
          title: '网络异常',
          message: '请检查网络',
        ),
      ),
    ]) {
      await tester.pumpWidget(
        MaterialApp(
          theme: UbaaTheme.light(),
          home: UiDiagnosticsScope(
            onErrorShown: recorder.uiErrorShown,
            child: Scaffold(
              body: HealthCloudView(
                key: ValueKey(error.code),
                read: (_) async => throw error,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(FriendlyErrorCard), findsOneWidget);
    }

    expect(sink.records, isEmpty);
  });
}
