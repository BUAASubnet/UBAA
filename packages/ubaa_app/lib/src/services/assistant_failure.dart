import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart'
    show LocalDiagnostics, CoreErrorPayload, UiErrorMapper;
import '../../diagnostic_operation.dart';
import '../platform/diagnostics.dart' show DiagnosticStage;

AiPhase assistantFailurePhase(Object error) =>
    error is BridgeAiError &&
            (error.failure == BridgeAiFailure.cancelled ||
                error.providerIssue == ProviderIssue.cancelled) ||
        error is BridgeAiProviderError &&
            error.issue == ProviderIssue.cancelled ||
        error is AiException &&
            error.providerIssue == ProviderIssue.cancelled.name
    ? AiPhase.cancelled
    : AiPhase.failed;

AiException assistantFailure(Object error) {
  if (error is AiException) return error;
  if (error is BridgeAiProviderError) {
    return AiException(
      probeIssue(error.issue),
      providerIssue: error.issue.name,
      httpStatus: error.status,
    );
  }
  if (error is BridgeAiError) {
    final issue = error.providerIssue;
    final message = issue != null
        ? probeIssue(issue)
        : switch (error.failure) {
            BridgeAiFailure.sensitiveInput => '内容可能含凭据，请移除密钥、密码或令牌后再试',
            BridgeAiFailure.authentication => '模型服务拒绝访问，请检查 API 密钥',
            BridgeAiFailure.rateLimited => '模型服务已限流或额度不足',
            BridgeAiFailure.configuration => '请检查服务地址、模型名和接口兼容性',
            BridgeAiFailure.invalidResponse => '模型未返回可用内容，请检查模型是否支持所需功能',
            BridgeAiFailure.contextLimit => '本轮必要内容超过模型上下文预算，请缩小查询范围或拆分任务',
            BridgeAiFailure.history => '本机对话历史不可用，请稍后重试',
            BridgeAiFailure.workspace => '本机工作区文件读写失败，请重试',
            BridgeAiFailure.cancelled => '本次请求已取消',
            BridgeAiFailure.unavailable => '无法连接模型服务，请检查网络和服务地址',
          };
    return AiException(
      message,
      providerIssue: issue?.name,
      httpStatus: error.httpStatus,
    );
  }
  return const AiException('无法连接模型服务，请检查网络和服务地址');
}

UbaaErrorCode assistantErrorCode(Object error, [AiException? failure]) {
  final resolved = failure ?? assistantFailure(error);
  final reason =
      resolved.providerIssue ??
      (error is BridgeAiError ? error.failure.name : null);
  return switch (reason) {
    'transport' => UbaaErrorCode.networkError,
    'authentication' => UbaaErrorCode.permissionDenied,
    'invalidResponse' => UbaaErrorCode.parseError,
    'parameters' ||
    'configuration' ||
    'sensitiveInput' ||
    'contextLimit' => UbaaErrorCode.invalidInput,
    'history' || 'workspace' => UbaaErrorCode.internalError,
    'rateLimited' ||
    'unavailable' ||
    'endpoint' => UbaaErrorCode.upstreamUnavailable,
    _ => switch (resolved.httpStatus) {
      401 || 403 => UbaaErrorCode.permissionDenied,
      408 || 504 => UbaaErrorCode.timeout,
      429 => UbaaErrorCode.upstreamUnavailable,
      final s? when s >= 500 => UbaaErrorCode.upstreamUnavailable,
      final s? when s >= 400 => UbaaErrorCode.businessRejected,
      _ => UbaaErrorCode.internalError,
    },
  };
}

UiError? mapAssistantError(Object error) {
  if (assistantFailurePhase(error) == AiPhase.cancelled) return null;
  final failure = assistantFailure(error);
  return const UiErrorMapper().fromCore(
    CoreErrorPayload(
      code: assistantErrorCode(error, failure),
      issueId: failure.issueId,
    ),
  );
}

AiException diagnoseAssistantFailure(
  Object error,
  LocalDiagnostics? log,
  Duration elapsed,
) {
  final failure = assistantFailure(error);
  if (log == null ||
      failure.issueId != null ||
      assistantFailurePhase(error) == AiPhase.cancelled) {
    return failure;
  }
  final reason =
      failure.providerIssue ??
      (error is BridgeAiError ? error.failure.name : null);
  final code = assistantErrorCode(error, failure);
  final issue = log.record(
    operation: DiagnosticOperation.assistant,
    error: const UiErrorMapper().fromCore(CoreErrorPayload(code: code)),
    stage: DiagnosticStage.assistant,
    providerIssue: reason,
    httpStatus: failure.httpStatus,
    latency: elapsed,
  );
  return AiException(
    failure.message,
    providerIssue: failure.providerIssue,
    httpStatus: failure.httpStatus,
    issueId: issue.issueId,
  );
}

/// 只显示固定诊断。提供方响应和底层错误链不交给界面。
String probeIssue(ProviderIssue issue) => switch (issue) {
  ProviderIssue.configuration => '请检查服务地址、模型名和连接设置。',
  ProviderIssue.authentication => '服务拒绝访问，请检查 API 密钥和模型权限。',
  ProviderIssue.endpoint => '未找到接口，请核对服务地址、路径和模型名。',
  ProviderIssue.parameters => '服务不接受请求参数，请检查方言和工具调用设置。',
  ProviderIssue.rateLimited => '模型服务已限流，请检查配额或稍后再试。',
  ProviderIssue.transport => '请求超时或连接中断，请检查网络和服务状态。',
  ProviderIssue.unavailable => '模型服务暂时不可用，请稍后再试。',
  ProviderIssue.invalidResponse => '未收到有效回答，请检查模型和响应格式。',
  ProviderIssue.sensitiveInput => '内容包含凭据，已停止发送。',
  ProviderIssue.cancelled => '本次检查已取消。',
};
