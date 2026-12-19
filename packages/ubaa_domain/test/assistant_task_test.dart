import 'package:test/test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('新建、改址或旧版服务需要确认，等价地址和同服务改模型无需重复确认', () {
    const saved = AiModelProfile(
      consentConfirmed: true,
      id: 'service',
      name: '服务',
      baseUrl: 'https://API.deepseek.com:443/v1/chat/completions/',
      model: 'demo',
    );
    expect(saved.consentConfirmed, isTrue);
    expect(saved.requiresConfirmation(null), isTrue);
    final same = saved.copyWith(baseUrl: 'https://api.deepseek.com/v1');
    expect(same.matchesTask(saved), isTrue);
    expect(same.copyWith(model: 'other').requiresConfirmation(saved), isFalse);
    final moved = saved.copyWith(baseUrl: 'https://api.deepseek.com/v2');
    expect(moved.consentConfirmed, isFalse);
    expect(moved.requiresConfirmation(saved), isTrue);
    final legacy = saved.copyWith(consentConfirmed: false);
    expect(saved.requiresConfirmation(legacy), isTrue);
    expect(saved.matchesTask(legacy), isFalse);
  });
  test('工具步骤和逐项回执不占用文字通道', () {
    final events = <AiTaskEvent>[];
    final tools = AiTurnTools(
      onCard: (_) => fail('任务不能转成旧卡片再发一次'),
      onTask: events.add,
    );
    tools.onTask(
      AiLedgerReceipt(
        BigInt.one,
        'renew_library_loans',
        '图书',
        AiLedgerState.unknown,
        null,
        null,
      ),
    );
    expect((events.single as AiLedgerReceipt).state, AiLedgerState.unknown);
  });
  test('异常回执需要置顶核对', () {
    for (final state in AiLedgerState.values) {
      final item = AiLedgerReceipt(
        BigInt.one,
        'book_or_cancel_space',
        '研讨室',
        state,
        null,
        null,
      );
      expect(
        item.attention,
        [
          AiLedgerState.unknown,
          AiLedgerState.possiblySent,
          AiLedgerState.rejected,
        ].contains(state),
      );
    }
  });
}
