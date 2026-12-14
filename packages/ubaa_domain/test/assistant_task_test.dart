import 'package:test/test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('按 ADR 0014 划分日常与敏感两级权限，旧全权不扩大范围', () {
    const old = AiModelProfile(
      id: 'service',
      name: '服务',
      baseUrl: 'https://API.deepseek.com:443/v1/chat/completions/',
      model: 'deepseek-flash',
      fullAccess: true,
      campusAccess: true,
    );
    expect(old.allows(AiDataCategory.loans), isFalse);
    final routine = old.copyWith(
      permissions: AiProfilePermissions(categories: aiRoutineDataCategories),
    );
    expect(routine.allows(AiDataCategory.grades), isTrue);
    expect(routine.allows(AiDataCategory.loans), isTrue);
    expect(routine.allows(AiDataCategory.finance), isFalse);
    expect(routine.allows(AiDataCategory.health), isFalse);
    expect(routine.allows(AiDataCategory.files), isFalse);
    expect(
      aiRoutineDataCategories.intersection(aiSensitiveDataCategories),
      isEmpty,
    );
  });
  test('卡片、权限和逐项回执不占用文字通道', () {
    final events = <AiTaskEvent>[];
    final tools = AiTurnTools(
      onCard: (_) => fail('任务不能转成旧卡片再发一次'),
      onTask: events.add,
    );
    tools.onTask(
      const AiTaskReceipt(
        index: 1,
        kind: AiTaskAction.renew,
        status: AiTaskWriteStatus.unknown,
      ),
    );
    expect((events.single as AiTaskReceipt).status, AiTaskWriteStatus.unknown);
  });

  test('已发送或发送状态未知的回执不能作为重发入口', () {
    for (final status in AiTaskWriteStatus.values) {
      final receipt = AiTaskReceipt(
        index: 0,
        kind: AiTaskAction.reserve,
        status: status,
      );
      expect(
        receipt.blocksReplay,
        ![
          AiTaskWriteStatus.notExecuted,
          AiTaskWriteStatus.notSent,
        ].contains(status),
      );
    }
    expect(const AiMessage(text: '旧记录', fromUser: false).cards, isEmpty);
  });
}
