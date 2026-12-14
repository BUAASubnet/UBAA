import 'package:test/test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('流式探测只有一个片段不切普通模式，诊断不随能力记录保存', () {
    const AiCapabilities result = (
      streaming: false,
      tools: false,
      nonStreaming: false,
      structuredOutput: true,
      streamIssue: '没有观察到多段文本',
      toolIssue: '工具未通过',
    );
    expect(result.record, (
      streaming: false,
      tools: false,
      nonStreaming: false,
      structuredOutput: true,
    ));
  });
  test('按 ADR 0014 划分日常与敏感资料，不开放邮件正文和消费明细', () {
    expect(aiSensitiveDataCategories, {
      AiDataCategory.files,
      AiDataCategory.finance,
      AiDataCategory.health,
    });
    expect(
      aiTaskCategories.intersection({
        AiDataCategory.mailBody,
        AiDataCategory.cardTransactions,
      }),
      isEmpty,
    );
    expect(aiRoutineDataCategories.every((c) => !c.sensitive), isTrue);
    expect(aiRoutineDataCategories.length, 15);
    expect(
      aiRoutineDataCategories.union(aiSensitiveDataCategories),
      aiTaskCategories,
    );
  });
  test('只取消本次模型检查，重复点击不影响下一次', () async {
    final first = AiRequestCancellation();
    final next = AiRequestCancellation();
    first.cancel();
    first.cancel();
    await first.cancelled;
    expect(first.isCancelled, isTrue);
    expect(next.isCancelled, isFalse);
  });
}
