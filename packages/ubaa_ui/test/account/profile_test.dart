import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_ui/ubaa_ui.dart';
import '../support/navigation.dart';
import '../support/home_shell_harness.dart';

const _profile = UserSummary(
  username: 'fixture-login',
  displayName: '合成同学',
  schoolId: 'school-fixture',
  email: 's***t@example.invalid',
  phone: '000****0000',
  idCardTypeName: '合成证件类型',
);

void main() {
  testWidgets('设置移除常规连接模式并仅在诊断与排障保留重置网络与路由按钮', (tester) async {
    var resets = 0;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1200);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: UbaaTheme.light(),
        home: ShellFixture(
          user: _profile,
          snapshots: resolvedHomeSnapshots(),
          onResetNetworkRouting: () async => resets++,
        ).build(),
      ),
    );
    await tester.pumpAndSettle();
    await openUtility(tester, '设置');
    expect(find.text('连接模式'), findsNothing);
    expect(find.byKey(const ValueKey('route-policy-auto')), findsNothing);
    expect(find.byKey(const ValueKey('route-policy-direct')), findsNothing);
    expect(find.byKey(const ValueKey('route-policy-webvpn')), findsNothing);

    expect(find.text('诊断与排障'), findsOneWidget);
    final resetBtn = find.byKey(
      const ValueKey('settings-reset-network-routing'),
    );
    await tester.ensureVisible(resetBtn);
    await tester.pumpAndSettle();
    expect(find.text('重置网络连接与路由状态'), findsOneWidget);
    await tester.tap(resetBtn);
    await tester.pumpAndSettle();
    expect(resets, 1);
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

  testWidgets('清除时账号已变更，提示清除未完成并重新核实，不能直接建议重试', (tester) async {
    final profile = ValueNotifier<UserSummary?>(_profile);
    addTearDown(profile.dispose);
    const message = '登录状态已变化或无法确认，本机数据清除未完成。请重新核实账号后再清除。';
    await _mount(
      tester,
      profile,
      [],
      onClear: () async => throw const UiError(
        code: UbaaErrorCode.operationConflict,
        title: '本机数据清除未完成',
        message: message,
      ),
    );
    await openUtility(tester, '设置');
    await _tap(tester, '退出并清除本机数据');
    await _tap(tester, '退出并清除');
    expect(find.text(message), findsOneWidget);
    expect(find.text('部分本机数据未清除，请重试'), findsNothing);
  });

  testWidgets('清除确认期间换账号，旧确认不能清除新账号', (tester) async {
    final profile = ValueNotifier<UserSummary?>(_profile);
    addTearDown(profile.dispose);
    var clears = 0;
    await _mount(tester, profile, [], onClear: () async => clears++);
    await openUtility(tester, '设置');
    await _tap(tester, '退出并清除本机数据');
    expect(find.text('退出并清除数据？'), findsOneWidget);
    expect(find.textContaining('删除当前账号在本机的全部缓存、自建日程'), findsOneWidget);
    expect(find.textContaining('模型服务配置、API 密钥、AI 对话和个人记忆'), findsOneWidget);
    expect(find.textContaining('助手同步密钥'), findsOneWidget);
    expect(find.textContaining('学校服务器上的数据和云盘备份不受影响'), findsOneWidget);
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
        builder: (context, user, _) => ShellFixture(
          user: user,
          snapshots: resolvedHomeSnapshots(),
          onRefresh: () async => reads.add('refresh'),
          onRetryFeature: (_) async => reads.add('retry'),
          onFeatureQuery: (_, _) async => reads.add('query'),
          onLogoutAndClearAccount: onClear ?? () async {},
        ).build(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await openUtility(tester, '我的资料');
}
