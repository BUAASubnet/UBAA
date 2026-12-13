import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

AiPhase assistantFailurePhase(Object error) =>
    error is BridgeAiError && error.failure == BridgeAiFailure.cancelled
    ? AiPhase.cancelled
    : AiPhase.failed;

AiException assistantFailure(Object error) {
  if (error is AiException) return error;
  if (error is BridgeAiProviderError) {
    return AiException(probeIssue(error.issue));
  }
  final failure = error is BridgeAiError ? error.failure : null;
  return AiException(switch (failure) {
    BridgeAiFailure.sensitiveInput => '内容可能含凭据，请移除密钥、密码或令牌后再试',
    BridgeAiFailure.authentication => '模型服务拒绝访问，请检查 API 密钥',
    BridgeAiFailure.rateLimited => '模型服务已限流或额度不足',
    BridgeAiFailure.configuration => '请检查服务地址、模型名和接口兼容性',
    BridgeAiFailure.agendaClarify =>
      '未执行。请补充标题、日期和时间，或核对要修改的事项。新建时也可以点“从通知导入”，编辑原文后核对草稿。',
    BridgeAiFailure.agendaNotPending => '这条消息已处理或正在处理，请先核对日程。',
    BridgeAiFailure.agendaHistory => '无法核对对话授权，未执行日程操作。',
    BridgeAiFailure.incompleteAgenda => '请一次输入一项，补全日期和起止时间',
    BridgeAiFailure.invalidResponse => '模型未返回可用内容，请检查模型是否支持所需功能',
    BridgeAiFailure.history => '本机历史不可用，请重试或使用临时对话',
    BridgeAiFailure.cancelled => '本次请求已取消',
    BridgeAiFailure.unavailable || null => '无法连接模型服务，请检查网络和服务地址',
  }, clarifyAgenda: failure == BridgeAiFailure.agendaClarify);
}

/// 只显示固定诊断。提供方响应和底层错误链不交给界面。
String probeIssue(BridgeAiProviderIssue issue) => switch (issue) {
  BridgeAiProviderIssue.configuration => '请检查服务地址、模型名和连接设置。',
  BridgeAiProviderIssue.authentication => '服务拒绝访问，请检查 API 密钥和模型权限。',
  BridgeAiProviderIssue.endpoint => '未找到接口，请核对服务地址、路径和模型名。',
  BridgeAiProviderIssue.parameters => '服务不接受请求参数，请检查方言和工具调用设置。',
  BridgeAiProviderIssue.rateLimited => '模型服务已限流，请检查配额或稍后再试。',
  BridgeAiProviderIssue.transport => '请求超时或连接中断，请检查网络和服务状态。',
  BridgeAiProviderIssue.unavailable => '模型服务暂时不可用，请稍后再试。',
  BridgeAiProviderIssue.invalidResponse => '未收到有效回答，请检查模型和响应格式。',
  BridgeAiProviderIssue.sensitiveInput => '内容包含凭据，已停止发送。',
  BridgeAiProviderIssue.cancelled => '本次检查已取消。',
};
