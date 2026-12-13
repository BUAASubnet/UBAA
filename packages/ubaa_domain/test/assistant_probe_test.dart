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
  test('配置页只显示当前任务可用的类别，不包含其余日常信息', () {
    expect(aiTaskCategories, {
      AiDataCategory.calendar,
      AiDataCategory.loans,
      AiDataCategory.venues,
      AiDataCategory.agenda,
    });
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
