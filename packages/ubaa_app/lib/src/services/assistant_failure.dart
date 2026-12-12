import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

AiPhase assistantFailurePhase(Object error) =>
    error is BridgeAiError && error.failure == BridgeAiFailure.cancelled
    ? AiPhase.cancelled
    : AiPhase.failed;

AiException assistantFailure(Object error) {
  if (error is AiException) return error;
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

String probeIssue(BridgeAiFailure? failure, String fallback) =>
    switch (failure) {
      null ||
      BridgeAiFailure.configuration ||
      BridgeAiFailure.invalidResponse => fallback,
      BridgeAiFailure.authentication ||
      BridgeAiFailure.rateLimited ||
      BridgeAiFailure.sensitiveInput ||
      BridgeAiFailure.incompleteAgenda ||
      BridgeAiFailure.agendaClarify ||
      BridgeAiFailure.agendaNotPending ||
      BridgeAiFailure.agendaHistory ||
      BridgeAiFailure.history ||
      BridgeAiFailure.cancelled ||
      BridgeAiFailure.unavailable => assistantFailure(
        BridgeAiError(failure: failure),
      ).message,
    };
