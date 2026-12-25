import 'package:test/test.dart';
import 'package:ubaa_app/domain.dart';

void main() {
  test('流式探测只有一个片段不切普通模式，诊断不随能力记录保存', () {
    const AiCapabilities result = (
      protocol: AiProtocol.openAiResponses,
      vision: AiSupport.unknown,
      reasoning: AiSupport.unknown,
      streaming: AiSupport.unknown,
      tools: AiSupport.unsupported,
      nonStreaming: false,
      streamIssue: '没有观察到多段文本',
      toolIssue: '工具未通过',
    );
    expect(result.record, (
      vision: AiSupport.unknown,
      reasoning: AiSupport.unknown,
      streaming: AiSupport.unknown,
      tools: AiSupport.unsupported,
      nonStreaming: false,
    ));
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
