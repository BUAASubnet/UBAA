import 'package:clock/clock.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_test_support/navigation.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../../support/host_harness.dart';

void main() {
  testWidgets('每日课程通过宿主调用注入的扫码能力并刷新状态', (tester) {
    return withClock(Clock.fixed(DateTime.utc(2026, 11, 19, 0, 10)), () async {
      final backend = _Backend();
      final scanner = MemoryQrScanner(value: '合成的相机识别内容');
      await tester.pumpWidget(
        buildTestHost(
          backend: backend,
          qrScanner: scanner,
          initialDestination: UiDestination.study,
        ),
      );
      await tester.pumpAndSettle();
      await openFeature(tester, FeatureId.signin);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '上课'));
      await tester.pumpAndSettle();

      expect(scanner.scanCount, 1);
      expect(backend.scanned, ['合成的相机识别内容']);
      expect(backend.submitted, backend.scanned);
      expect(backend.qrTargets, isEmpty);
      final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      final row = shell.reads.snapshots[FeatureId.signin]!.details.single;
      expect((row.presentation as SigninPresentation).signStatus, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  testWidgets('取码限流经宿主保留诊断提示', (tester) {
    return withClock(Clock.fixed(DateTime.utc(2026, 11, 19, 0, 10)), () async {
      final backend = _Backend()
        ..qrError = BackendException(
          UbaaErrorCode.upstreamUnavailable,
          kind: UbaaErrorKind.upstream,
          diagnostic: ErrorDiagnostic.parse(
            '{"source":"crates/ubaa_core/src/error/mod.rs:140","stage":"http","reason":"http_rate_limited"}',
          ),
        );
      await tester.pumpWidget(
        buildTestHost(
          backend: backend,
          initialDestination: UiDestination.study,
        ),
      );
      await tester.pumpAndSettle();
      await openFeature(tester, FeatureId.signin);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('上课二维码'));
      await tester.pumpAndSettle();
      expect(find.text('请稍后再次操作'), findsOneWidget);
      expect(backend.qrTargets, ['课次']);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });

  testWidgets('二维码面板经宿主在线查询，上课后关闭并更新课程状态', (tester) {
    return withClock(Clock.fixed(DateTime.utc(2026, 11, 19, 0, 10)), () async {
      final backend = _Backend();
      await tester.pumpWidget(
        buildTestHost(
          backend: backend,
          initialDestination: UiDestination.study,
        ),
      );
      await tester.pumpAndSettle();
      await openFeature(tester, FeatureId.signin);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('上课二维码'));
      await tester.pumpAndSettle();
      expect(backend.qrTargets, ['课次']);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(backend.statusReads, 1);
      final shell = tester.widget<UbaaMainShell>(find.byType(UbaaMainShell));
      final row = shell.reads.snapshots[FeatureId.signin]!.details.single;
      expect((row.presentation as SigninPresentation).signStatus, 1);
      await tester.pump(const Duration(seconds: 6));
      expect(backend.statusReads, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}

final class _Backend
    implements
        UbaaBackend,
        SigninQrBackend,
        SigninReadbackBackend,
        SigninScanBackend {
  int statusReads = 0;
  BackendException? qrError;
  final qrTargets = <String>[];
  final scanned = <String>[];
  final submitted = <String>[];

  @override
  Future<AuthStatus> authStatus() async => AuthStatus.signedIn;
  @override
  Future<UserSummary?> userInfo() async =>
      const UserSummary(username: 'synthetic');
  @override
  Future<void> prepareLogin(RoutePolicy policy) async {}
  @override
  Future<void> login(LoginInput input) async {}
  @override
  Future<void> logout() async {}
  @override
  Future<FeatureResult> loadFeature(FeatureId feature) async =>
      feature == FeatureId.signin ? _result(0) : const FeatureResult.empty();
  @override
  Future<FeatureResult> readSigninAfterWrite() async {
    statusReads++;
    return _result(1);
  }

  @override
  Future<SigninQr> fetchSigninQr(String courseId, Duration offset) async {
    qrTargets.add(courseId);
    if (qrError case final error?) throw error;
    return const SigninQr(content: '合成二维码', timestamp: 1700000000000);
  }

  @override
  ScannedSigninQr parseSigninScanQr(String raw) {
    scanned.add(raw);
    return const ScannedSigninQr(courseId: '课次', timestamp: '1700000000000');
  }

  @override
  Future<SigninScanPreparation> prepareSigninScan() async =>
      _PreparedScan(this);

  Future<bool> performSigninScan(String qrContent) async {
    submitted.add(qrContent);
    return true;
  }

  FeatureResult _result(int signStatus) => FeatureResult.success(
    details: [
      FeatureDetail(
        title: '合成课程',
        presentation: SigninPresentation(
          courseId: '课次',
          actionTarget: '课次',
          classBeginTime: '08:00',
          classEndTime: '09:40',
          signStatus: signStatus,
        ),
        actions: [
          SigninPerformAction(
            scheduleId: '课次',
            eligibility: signStatus == 1
                ? ActionEligibility.denied
                : ActionEligibility.allowed,
          ),
        ],
      ),
    ],
  );
}

final class _PreparedScan implements SigninScanPreparation {
  _PreparedScan(this.backend);
  final _Backend backend;
  @override
  Future<bool> submit(String content) => backend.performSigninScan(content);
  @override
  void cancel() {}
}
