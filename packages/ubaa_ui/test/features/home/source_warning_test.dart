import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/src/theme.dart';
import '../../support/home_harness.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets('首页在${dark ? '暗色' : '亮色'}主题下不渲染吵闹的来源重试横幅与未定周次提示', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(402, 874);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: dark ? UbaaTheme.dark() : UbaaTheme.light(),
          home: Scaffold(
            body: HomeHarness(
              user: null,
              visible: true,
              cacheEpoch: 0,
              homeClock: Clock.fixed(DateTime.utc(2026, 11, 5, 11)),
              snapshots: {
                for (final feature in FeatureId.values)
                  feature: FeatureSnapshot(
                    feature: feature,
                    status: [FeatureId.spoc, FeatureId.judge].contains(feature)
                        ? FeatureLoadStatus.failure
                        : FeatureLoadStatus.empty,
                  ),
              },
              onFeatureTap: (_) {},
              onTodoTap: (_) {},
              onRetryFeature: (_) async {},
              onRefresh: () async {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('home-source-warning')), findsNothing);
      expect(find.text('当前周次未确定，暂不显示阳光打卡提醒'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
