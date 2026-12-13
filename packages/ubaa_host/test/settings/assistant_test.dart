import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_platform/shared_accounts.dart'
    show AiProfile, AiProfileStore;
import 'package:ubaa_test_support/ubaa_test_support.dart';
import 'package:ubaa_ui/ubaa_ui.dart';

import '../support/host_harness.dart';

void main() {
  _modelSettingsTests();
  _temporaryChatTests();
  testWidgets('助手须点选页面才进入数据与隐私，清缓存仍需原生确认', (tester) async {
    await tester.runAsync(() async {
      final materials = syntheticMaterials(MemoryMaterials(), tester: tester);
      await materials.probe();
      final accounts = SecureLocalAccountStore(materials);
      await accounts.retain('fixture-user', retainSession: true);
      await AiProfileStore.fromSnapshot(
        accounts,
        (await accounts.capture())!,
      ).setAssistantEnabled(true);
      final client = FakeBridgeSessionClient()..savedSession = true;
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
          localAccountStore: accounts,
        ),
      );
      Future<void> tap(Finder item) async {
        await pumpRecoveryUntil(tester, () => item.evaluate().isNotEmpty);
        await tester.ensureVisible(item);
        await tester.tap(item);
      }

      await tap(find.byTooltip('打开 UBAA 助手'));
      await tap(find.text('校园资料与导航'));
      await tap(find.text('打开页面'));
      expect(find.text('清理缓存'), findsNothing);
      await tap(find.text('数据与隐私'));
      await tap(find.text('清理缓存'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('清理本机缓存？').evaluate().isNotEmpty,
      );
      await tap(find.text('取消'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('清理本机缓存？').evaluate().isEmpty,
      );
      expect(find.text('本机缓存'), findsOneWidget);
      expect((await accounts.read())!.account, isNotNull);
    });
  });

  testWidgets('正式首页无模型也可管理跟进，账号失效关闭目标页', (tester) async {
    await tester.runAsync(() async {
      final materials = syntheticMaterials(MemoryMaterials(), tester: tester);
      await materials.probe();
      final accounts = SecureLocalAccountStore(materials);
      await accounts.retain('fixture-user', retainSession: true);
      await AiProfileStore.fromSnapshot(
        accounts,
        (await accounts.capture())!,
      ).setAssistantEnabled(true);
      final client = FakeBridgeSessionClient()..savedSession = true;
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
          localAccountStore: accounts,
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      );
      expect(find.byTooltip('目标跟进'), findsOneWidget);
      await tester.tap(find.byTooltip('目标跟进'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('管理目标').evaluate().isNotEmpty,
      );
      client.emitEvent(const AccountInvalidatedEvent(reason: '已退出账号'));
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );
      expect(find.text('管理目标'), findsNothing);
    });
  });
}

void _modelSettingsTests() {
  testWidgets('从首页进入助手，未配置时可打开模型设置，退出账号后关闭整个助手', (tester) async {
    await tester.runAsync(() async {
      final materials = syntheticMaterials(MemoryMaterials(), tester: tester);
      await materials.probe();
      final accounts = SecureLocalAccountStore(materials);
      await accounts.retain('fixture-user', retainSession: true);
      await AiProfileStore.fromSnapshot(
        accounts,
        (await accounts.capture())!,
      ).setAssistantEnabled(true);
      final client = FakeBridgeSessionClient()..savedSession = true;
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
          localAccountStore: accounts,
        ),
      );
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaMainShell).evaluate().isNotEmpty,
      );
      final entry = find.byTooltip('打开 UBAA 助手');
      expect(entry, findsOneWidget);
      await tester.tap(entry);
      await pumpRecoveryUntil(
        tester,
        () => find.text('设置模型服务').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('设置模型服务'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('连接第一个模型').evaluate().isNotEmpty,
      );
      expect(find.text('API 密钥'), findsOneWidget);
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('模型服务'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('添加服务').evaluate().isNotEmpty,
      );
      expect(find.text('还没有模型服务'), findsOneWidget);
      expect(find.text('个人记忆'), findsOneWidget);
      expect(find.text('助手加密同步'), findsOneWidget);
      client.emitEvent(const AccountInvalidatedEvent(reason: '已退出账号'));
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );
      expect(find.text('模型服务'), findsNothing);
      expect(find.text('UBAA 助手'), findsNothing);
    });
  });
}

void _temporaryChatTests() {
  testWidgets('从正式首页打开临时聊天，工具能力说明记忆隔离，账号失效后随会话关闭', (tester) async {
    await tester.runAsync(() async {
      final materials = syntheticMaterials(MemoryMaterials(), tester: tester);
      await materials.probe();
      final accounts = SecureLocalAccountStore(materials);
      await accounts.retain('fixture-user', retainSession: true);
      final id = (await accounts.read())!.account!.id;
      await AiProfileStore(materials, id).save(
        const AiProfile(
          id: '',
          name: '示例服务',
          baseUrl: 'https://example.invalid',
          model: 'demo',
          apiKey: 'fixture',
        ),
      );
      final client = FakeBridgeSessionClient()..savedSession = true;
      await tester.pumpWidget(
        buildTestHost(
          backend: FakeBridgeAdapter(accountClientFactory: (_, _) => client),
          localAccountStore: accounts,
        ),
      );
      Future<void> tap(Finder item) async {
        await pumpRecoveryUntil(tester, () => item.evaluate().isNotEmpty);
        await tester.tap(item);
      }

      await tap(find.byTooltip('打开 UBAA 助手'));
      await tap(find.text('临时对话'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('退出临时对话').evaluate().isNotEmpty,
      );
      await tap(find.byTooltip('更多操作'));
      await pumpRecoveryUntil(
        tester,
        () => find.text('工具能力').evaluate().isNotEmpty,
      );
      expect(find.text('本轮参考记忆'), findsNothing);
      expect(find.text('校园查询'), findsNothing);
      expect(find.text('单笔办理'), findsNothing);
      await tap(find.text('工具能力'));
      final isolation = find.textContaining('临时对话不使用个人记忆');
      await pumpRecoveryUntil(tester, () => isolation.evaluate().isNotEmpty);
      expect(find.textContaining('改日程、选课和预约需要核对并确认'), findsOneWidget);
      client.emitEvent(const AccountInvalidatedEvent(reason: '已退出账号'));
      await pumpRecoveryUntil(
        tester,
        () => find.byType(UbaaLoginView).evaluate().isNotEmpty,
      );
      expect(isolation, findsNothing);
      expect(find.text('退出临时对话'), findsNothing);
    });
  });
}
