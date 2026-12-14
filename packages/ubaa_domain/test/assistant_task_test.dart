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
