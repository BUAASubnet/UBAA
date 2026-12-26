import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';
import 'package:ubaa_test_support/navigation.dart';
import '../support/home_shell_harness.dart';
import '../support/typed_resources.dart' show fixtureStore;
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

const _profile = UserSummary(
  username: 'fixture-login',
  displayName: '合成同学',
  schoolId: 'school-fixture',
  email: 's***t@example.invalid',
  phone: '000****0000',
  idCardTypeName: '合成证件类型',
);

void main() {
  testWidgets('遮罩资料保持联系人保护且在线更新不退出个人页', (tester) async {
    final profile = ValueNotifier<UserSummary?>(
      UserSummary(
        username: 'f***r',
        displayName: '合***名',
        schoolId: 'T***1',
        accountScope: 'local-account',
        profileRoute: ConnectionMode.webVpn,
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
    expect(find.widgetWithText(AppBar, '我的'), findsOneWidget);
    expect(find.widgetWithText(AppBar, '我的资料'), findsNothing);
    expect(find.textContaining('fixture-user'), findsOneWidget);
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
    expect(find.textContaining('模型服务配置'), findsOneWidget);
    expect(find.textContaining('学校服务器上的数据和云盘备份不受影响'), findsOneWidget);
    profile.value = const UserSummary(username: 'new-account');
    await tester.pumpAndSettle();
    await _tap(tester, '退出并清除');
    expect(clears, 0);
    expect(find.byType(AlertDialog), findsNothing);
  });
  testWidgets('我的页面只显示姓名、学号与院系，不显示上游打码手机号和邮箱，不进入多余资料页且不触发读取', (tester) async {
    final profile = ValueNotifier<UserSummary?>(_profile);
    addTearDown(profile.dispose);
    final reads = <String>[];
    await _mount(tester, profile, reads);
    expect(find.textContaining('school-fixture'), findsOneWidget);
    expect(find.text(_profile.email!), findsNothing);
    expect(find.text(_profile.phone!), findsNothing);
    expect(find.text('手机号'), findsNothing);
    expect(find.text('邮箱'), findsNothing);
    expect(reads, isEmpty);
    await tester.tap(find.byKey(const ValueKey('me-profile')));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(AppBar, '我的资料'), findsNothing);
    expect(find.textContaining('school-fixture'), findsOneWidget);
    expect(reads, isEmpty);
  });

  testWidgets('同账号资料更新立即替换内容，换账号和退出移除旧内容', (tester) async {
    final profile = ValueNotifier<UserSummary?>(_profile);
    addTearDown(profile.dispose);
    await _mount(tester, profile, []);
    profile.value = const UserSummary(
      username: 'fixture-login',
      department: '新学院',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('新学院'), findsOneWidget);
    profile.value = const UserSummary(username: 'other-fixture');
    await tester.pumpAndSettle();
    expect(find.textContaining('新学院'), findsNothing);
    await openUtility(tester, '我的');
    expect(find.textContaining('other-fixture'), findsOneWidget);
    profile.value = null;
    await tester.pumpAndSettle();
    expect(find.textContaining('other-fixture'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('退出登录先弹出确认对话框，取消不退出，确认后才执行', (tester) async {
    final profile = ValueNotifier<UserSummary?>(_profile);
    addTearDown(profile.dispose);
    var logouts = 0;
    await _mount(tester, profile, [], onLogout: () async => logouts++);
    await _tap(tester, '退出登录');
    expect(find.text('退出登录？'), findsOneWidget);
    await _tap(tester, '取消');
    expect(logouts, 0);
    await _tap(tester, '退出登录');
    expect(find.text('退出登录？'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('退出登录'),
      ),
    );
    await tester.pumpAndSettle();
    expect(logouts, 1);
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
  Future<void> Function()? onLogout,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(390, 1100);
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final client = FakeBridgeSessionClient();
  final store = fixtureStore(client);
  addTearDown(() {
    expect(client.fetchedCoreSlots, isEmpty);
    expect(client.fetchedDynamicSlots, isEmpty);
  });
  await tester.pumpWidget(
    MaterialApp(
      theme: UbaaTheme.light(),
      home: ValueListenableBuilder<UserSummary?>(
        valueListenable: profile,
        builder: (context, user, _) => ShellFixture(
          user: user,
          store: store,
          onRefresh: () async => reads.add('refresh'),
          onRetryFeature: (_) async => reads.add('retry'),
          onLogout: onLogout ?? () async {},
          onLogoutAndClearAccount: onClear ?? () async {},
        ).build(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  await openUtility(tester, '我的');
}
