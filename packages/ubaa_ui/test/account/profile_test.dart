import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_test_support/async_pause.dart';
import 'package:ubaa_test_support/recovery.dart' show FakeRecoveryBackend;
import 'package:ubaa_ui/ubaa_ui.dart';
import '../support/navigation.dart';

const _profile = UserSummary(
  username: 'fixture-login',
  displayName: '合成同学',
  schoolId: 'school-fixture',
  email: 's***t@example.invalid',
  phone: '000****0000',
  idCardTypeName: '合成证件类型',
);

void main() {
  testWidgets('首页恢复重建期间点击已选的直连可撤回暂存路线', (tester) async {
    final factory = AsyncPause();
    final saved = ValueNotifier(RoutePolicy.direct);
    addTearDown(saved.dispose);
    final previous = _RouteBackend(saved);
    final replacement = _RouteBackend(saved);
    final controller = AppController(
      backend: previous,
      backendFactory: () async {
        await factory.pause();
        return replacement;
      },
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => UbaaMainShell(
            initialDestination: UiDestination.home,
            user: controller.user,
            snapshots: controller.snapshots,
            routePolicy: controller.loginForm.routePolicy,
            connecting:
                controller.sessionRecoveryStatus ==
                SessionRecoveryStatus.restoring,
            onRefresh: () async {},
            onRetryFeature: (_) async {},
            onFeatureQuery: (_, _) async {},
            onLogout: () async {},
            onLogoutAndClearAccount: () async {},
            onRoutePolicyChanged: (policy) {
              unawaited(controller.setRoutePolicy(policy));
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await openUtility(tester, '设置');
    previous.authError = const BackendException(
      UbaaErrorCode.internalError,
      clientDisposed: true,
    );
    final recovering = controller.resumeSession();
    try {
      await tester.pump();
      await tester.runAsync(
        () => factory.reached.timeout(const Duration(seconds: 5)),
      );
      final webvpn = find.byKey(const ValueKey('route-policy-webvpn'));
      final direct = find.byKey(const ValueKey('route-policy-direct'));
      await tester.ensureVisible(webvpn);
      await tester.tap(webvpn);
      await tester.pump();
      expect(tester.widget<ListTile>(direct).selected, isTrue);
      await tester.ensureVisible(direct);
      await tester.tap(direct);
      expect(controller.hasQueuedRouteSelection, isFalse);
    } finally {
      factory.release();
      await tester.pumpAndSettle();
      await recovering;
    }
    expect(previous.requested, isEmpty);
    expect(replacement.requested, isEmpty);
    expect(saved.value, RoutePolicy.direct);
    expect(controller.loginForm.routePolicy, RoutePolicy.direct);
  });

  testWidgets('遮罩资料保持联系人保护且在线更新不退出个人页', (tester) async {
    final profile = ValueNotifier<UserSummary?>(
      UserSummary(
        username: 'f***r',
        displayName: '合***名',
        schoolId: 'T***1',
        accountScope: 'local-account',
        profileRoute: ConnectionMode.webvpn,
        profileEvidence: DataEvidence(
          accountId: 'local-account',
          origin: DataOrigin.persisted,
          fetchedAt: DateTime(2026, 9, 22, 8),
          complete: true,
          savedForOffline: true,
        ),
        profileNotice: '资料暂未更新，保留上次内容',
      ),
    );
    addTearDown(profile.dispose);
    await _mount(tester, profile, []);
    expect(find.text('合***名'), findsWidgets);
    expect(find.text('资料暂未更新，保留上次内容'), findsOneWidget);
    profile.value = const UserSummary(
      username: 'fixture-user',
      accountScope: 'local-account',
      displayName: '线上合成姓名',
    );
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '我的资料'), findsOneWidget);
    expect(find.text('fixture-user'), findsOneWidget);
  });

  testWidgets('清除确认期间换账号，旧确认不能清除新账号', (tester) async {
    final profile = ValueNotifier<UserSummary?>(_profile);
    addTearDown(profile.dispose);
    var clears = 0;
    await _mount(tester, profile, [], onClear: () async => clears++);
    await openUtility(tester, '设置');
    await _tap(tester, '退出并清除本机数据');
    expect(find.text('退出并清除数据？'), findsOneWidget);
    profile.value = const UserSummary(username: 'new-account');
    await tester.pumpAndSettle();
    await _tap(tester, '退出并清除');
    expect(clears, 0);
    expect(find.byType(AlertDialog), findsNothing);
  });
  testWidgets('资料直接显示上游遮罩联系人，返回再进入不触发读取', (tester) async {
    final profile = ValueNotifier<UserSummary?>(_profile);
    addTearDown(profile.dispose);
    final reads = <String>[];
    await _mount(tester, profile, reads);
    expect(find.text('school-fixture'), findsOneWidget);
    expect(find.text(_profile.email!), findsOneWidget);
    expect(find.text(_profile.phone!), findsOneWidget);
    expect(reads, isEmpty);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await openUtility(tester, '我的资料');
    expect(find.text(_profile.email!), findsOneWidget);
    expect(find.text(_profile.phone!), findsOneWidget);
    expect(reads, isEmpty);
  });

  testWidgets('同账号资料更新立即替换内容，换账号和退出移除旧内容', (tester) async {
    final profile = ValueNotifier<UserSummary?>(_profile);
    addTearDown(profile.dispose);
    await _mount(tester, profile, []);
    profile.value = const UserSummary(
      username: 'fixture-login',
      email: 'new@example.invalid',
      phone: 'x',
    );
    await tester.pumpAndSettle();
    expect(find.text(_profile.email!), findsNothing);
    expect(find.text('x'), findsOneWidget);
    expect(find.text('new@example.invalid'), findsOneWidget);
    profile.value = const UserSummary(username: 'other-fixture');
    await tester.pumpAndSettle();
    expect(find.text('new@example.invalid'), findsNothing);
    await openUtility(tester, '我的资料');
    expect(find.text('other-fixture'), findsOneWidget);
    profile.value = null;
    await tester.pumpAndSettle();
    expect(find.text(_profile.email!), findsNothing);
    expect(find.text('new@example.invalid'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

class _RouteBackend extends FakeRecoveryBackend
    implements RoutePolicyBackend, RouteSettingsBackend {
  _RouteBackend(this.saved);

  final ValueNotifier<RoutePolicy> saved;
  final requested = <RoutePolicy>[];

  @override
  Future<BackendRouteSettings> routeSettings() async => BackendRouteSettings(
    defaultPolicy: saved.value,
    activeRoutes: ConnectionMode.values,
  );

  @override
  Future<BackendRouteSettings> setDefaultRoutePolicy(RoutePolicy policy) async {
    requested.add(policy);
    saved.value = policy;
    return routeSettings();
  }
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _mount(
  WidgetTester tester,
  ValueNotifier<UserSummary?> profile,
  List<String> reads, {
  Future<void> Function()? onClear,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 1100);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: ValueListenableBuilder<UserSummary?>(
        valueListenable: profile,
        builder: (context, user, _) => UbaaMainShell(
          initialDestination: UiDestination.home,
          user: user,
          snapshots: {
            for (final feature in FeatureId.values)
              feature: FeatureSnapshot(feature: feature),
          },
          routePolicy: RoutePolicy.auto,
          onRefresh: () async => reads.add('refresh'),
          onRetryFeature: (_) async => reads.add('retry'),
          onFeatureQuery: (_, _) async => reads.add('query'),
          onLogout: () async {},
          onLogoutAndClearAccount: onClear ?? () async {},
          onRoutePolicyChanged: (_) {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await openUtility(tester, '我的资料');
}
