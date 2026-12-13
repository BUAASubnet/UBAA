import 'package:test/test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('正式连接只允许新版明确授权的单本续借免确认，旧全权不扩大范围', () {
    const old = AiModelProfile(
      id: 'service',
      name: '服务',
      baseUrl: 'https://API.deepseek.com:443/v1/chat/completions/',
      model: 'deepseek-flash',
      fullAccess: true,
      campusAccess: true,
    );
    expect(old.supportsAutomaticRenewal, isTrue);
    expect(old.automaticRenewal, isFalse);
    final enabled = old.copyWith(
      permissions: AiProfilePermissions(automatic: true),
    );
    expect(enabled.automaticRenewal, isTrue);
    expect(enabled.allows(AiDataCategory.loans), isFalse);
    expect(
      enabled.copyWith(dialect: AiDialect.deepSeek).automaticRenewal,
      isTrue,
    );
    expect(
      enabled
          .copyWith(permissions: AiProfilePermissions.daily())
          .automaticRenewal,
      isFalse,
    );
    for (final other in [
      enabled.copyWith(model: 'deepseek-v4-pro'),
      enabled.copyWith(dialect: AiDialect.openAi),
      enabled.copyWith(baseUrl: 'https://api.deepseek.com/proxy'),
      enabled.copyWith(baseUrl: 'https://api.deepseek.com.example.org'),
      enabled.copyWith(
        probe: (
          streaming: true,
          tools: false,
          nonStreaming: false,
          structuredOutput: null,
        ),
      ),
    ]) {
      expect(other.supportsAutomaticRenewal, isFalse);
      expect(other.automaticRenewal, isFalse);
    }
  });
  test('卡片、权限和逐项回执不占用文字通道，旧业务历史仍可独立通知', () {
    final events = <AiTaskEvent>[];
    final saved = <bool>[];
    final tools = AiTurnTools(
      onCard: (_) => fail('任务不能转成旧卡片再发一次'),
      feedback: AiTurnFeedback(
        onTask: events.add,
        onBusinessHistory: saved.add,
      ),
    );
    tools.onTask!(
      const AiTaskReceipt(
        index: 1,
        kind: AiTaskAction.renew,
        status: AiTaskWriteStatus.unknown,
      ),
    );
    tools.onBusinessHistory!(false);
    expect((events.single as AiTaskReceipt).status, AiTaskWriteStatus.unknown);
    expect(saved, [false]);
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
