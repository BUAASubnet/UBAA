import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/services/assistant.dart';
import 'package:ubaa_app/src/services/assistant_business.dart';
import 'package:ubaa_app/src/session/app_session_writes.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/shared_accounts.dart';
import 'package:ubaa_test_support/fake_bridge.dart';
import 'package:ubaa_test_support/recovery.dart';

import 'business_fixture.dart';

class _Writes implements AppSessionWrites {
  @override
  dynamic noSuchMethod(Invocation invocation) => fail('不应进入其他业务写入');
}

void main() {
  final client = FakeBridgeSessionClient();
  final business = AssistantBusiness(
    client,
    _Writes(),
    ihome: () => null,
    report: (_) => fail('不应产生业务错误'),
  );
  test('每种文件提议只交给对应本机操作一次，缺少宿主能力时不伪造成功', () async {
    final seen = <AiFileKind>[];
    final ui = AiBusinessInteraction(
      choose: (_) async => fail('不应二次选择业务'),
      confirm: (_, _) async => fail('确认由文件流程负责'),
      files: (kind, current, {criteria}) async {
        expect(await current(), isTrue);
        seen.add(kind);
        return (summary: '本机回执', outcome: AiFileOutcome.completed);
      },
    );
    for (final kind in AiFileKind.values) {
      final op = BridgeAiBusiness.values.byName(kind.name);
      expect(
        await business.runVerified(
          decisionFor(op),
          prompt: op.name,
          ui,
          fullAccess: false,
          current: () async => true,
        ),
        '本机回执',
      );
      expect(seen.last, kind);
    }
    expect(seen, AiFileKind.values);
    expect(client.fetchedDynamicSlots, isEmpty);
    expect(
      await business.runVerified(
        decisionFor(BridgeAiBusiness.scanSave),
        prompt: '保存扫描件',
        AiBusinessInteraction(choose: ui.choose, confirm: ui.confirm),
        fullAccess: true,
        current: () async => true,
      ),
      contains('不支持'),
    );
  });
  for (final (outcome, phase) in [
    (AiFileOutcome.completed, AiPhase.applied),
    (AiFileOutcome.partial, AiPhase.partial),
    (AiFileOutcome.handoff, AiPhase.handoff),
    (AiFileOutcome.cancelled, AiPhase.cancelled),
    (AiFileOutcome.failed, AiPhase.failed),
    (AiFileOutcome.skipped, AiPhase.skipped),
    (AiFileOutcome.unknown, AiPhase.unknown),
  ]) {
    test('文件历史按结构化回执记录 $outcome，不依赖文案', () async {
      final phases = <AiPhase>[];
      await business.runVerified(
        decisionFor(BridgeAiBusiness.scanSave),
        AiBusinessInteraction(
          choose: (_) async => fail('不应选取'),
          confirm: (_, _) async => fail('不应提交'),
          files: (_, _, {criteria}) async =>
              (summary: '本机回执', outcome: outcome),
        ),
        prompt: '保存扫描件',
        fullAccess: true,
        current: () async => true,
        onPhase: phases.add,
      );
      expect(phases, [AiPhase.interaction, phase]);
    });
  }
  test('办理消息中的身份信息、文件、链接和提取码在打开模型前拦下', () async {
    final accounts = await savedAccounts() as SecureLocalAccountStore;
    final id = (await accounts.read())!.account!.id;
    final store = AiProfileStore(accounts.materials, id);
    await store.save(
      const AiProfile(
        id: '',
        name: '服务',
        baseUrl: 'https://example.invalid',
        model: 'test',
        apiKey: 'demo',
      ),
    );
    const sensitive = [
      '模型 API Key: fixture-key',
      '口令：合成内容',
      'https://fixture.invalid/share?token=sample',
    ];
    var opened = 0;
    final service = AccountAssistant(
      store,
      configDir: '/fixture',
      checkInput: ({required text}) => sensitive.contains(text),
      business: business,
      open:
          ({
            required baseUrl,
            required model,
            required apiKey,
            required options,
            required binding,
          }) async {
            opened++;
            throw StateError('不应打开模型');
          },
    );
    addTearDown(service.dispose);
    final selected = (await service.profiles()).single;
    for (final input in [
      '上传 /fixture/example.pdf',
      r'上传 C:\fixture\example',
      '转存 https://fixture.invalid/share',
      '转存收到的分享，提取码为 1234',
      '提交报告.pdf',
      '帮我签到，学号：12345678',
      '帮我预约，联系 00000000000',
      '报名时填写姓名：合成同学',
      '预约时用邮箱 demo@example.invalid',
    ]) {
      await expectLater(
        service.chat(
          input,
          expectedProfile: selected,
          tools: AiTurnTools(
            business: AiBusinessInteraction(
              choose: (_) async => fail('不应选择'),
              confirm: (_, _) async => fail('不应确认'),
            ),
            onCard: (_) => fail('不应产生卡片'),
          ),
        ),
        emitsError(
          isA<AiException>().having((e) => e.message, '提示', contains('本机')),
        ),
      );
    }
    for (final input in sensitive) {
      await expectLater(
        service.chat(
          input,
          expectedProfile: selected,
          tools: AiTurnTools(
            onBusiness: () => fail('不应办理'),
            onCard: (_) => fail('不应产生卡片'),
          ),
        ),
        emitsError(
          isA<AiException>().having((e) => e.message, '提示', contains('本机')),
        ),
      );
    }
    final interaction = AiBusinessInteraction(
      choose: (_) async => fail('不应选择'),
      confirm: (_, _) async => fail('不应提交'),
    );
    for (final historical in [false, true]) {
      await expectLater(
        service.chat(
          '上传到云盘',
          expectedProfile: selected,
          conversationId: historical ? '旧会话' : null,
          tools: AiTurnTools(
            business: interaction,
            onCard: (_) => fail('不应交付'),
            record: historical
                ? null
                : const AiRecordSelection(AiReadTopic.grades),
          ),
        ),
        emitsError(
          isA<AiException>().having((e) => e.message, '提示', contains('单独')),
        ),
      );
    }
    expect(opened, 0);
  });
}
