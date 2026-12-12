import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

import '../bridge/bridge_exceptions.dart';
import 'error_mapper.dart';

/// 调用方在确认请求仍属于当前账号后记录；业务正文不进入摘要。
extension DiagnosticCalls on LocalDiagnostics {
  UiError capture(
    DiagnosticOperation operation,
    Object cause,
    StackTrace stack, {
    WriteOperation? write,
    Duration? elapsed,
    bool background = false,
    String? relatedIssueId,
  }) {
    final issue = UbaaErrorMapper.fromObject(cause);
    if (cause is BackendException && cause.clientDisposed) return issue;
    return record(
      operation: operation,
      error: issue,
      feature: write?.feature,
      writeOperation: write,
      latency: elapsed,
      background: background,
      cause: cause is BackendException ? cause.cacheFailure ?? issue : cause,
      stackTrace: stack,
      relatedIssueId: relatedIssueId,
    );
  }

  /// 保留写入的各类业务回执。失败可以是正常返回值，也可以是异常。
  Future<ActionResult> observeWrite(
    WriteOperation operation,
    Future<ActionResult> Function() send, {
    required bool Function() isCurrent,
  }) async {
    final watch = Stopwatch()..start();
    try {
      final result = await send();
      if (!isCurrent()) {
        throw const BackendException(UbaaErrorCode.operationConflict);
      }
      if (result.success &&
          result.cacheFailure == null &&
          result.evaluationResult?.outcomeUnknown != true) {
        return result;
      }
      final code = result.evaluationResult?.outcomeUnknown == true
          ? UbaaErrorCode.outcomeUnknown
          : result.success
          ? UbaaErrorCode.internalError
          : UbaaErrorCode.businessRejected;
      final error =
          result.issue ??
          const UiErrorMapper().fromCore(
            CoreErrorPayload(
              code: code.wireName,
              resolvedRoute: result.resolvedRoute,
              retryable: false,
            ),
          );
      return result.withIssue(
        capture(
          result.success && code != UbaaErrorCode.outcomeUnknown
              ? DiagnosticOperation.readback
              : DiagnosticOperation.writeCommit,
          error,
          StackTrace.current,
          write: operation,
          elapsed: watch.elapsed,
        ),
      );
    } on Object catch (error, stack) {
      if (!isCurrent()) rethrow;
      final issue = capture(
        DiagnosticOperation.writeCommit,
        error,
        stack,
        write: operation,
        elapsed: watch.elapsed,
      );
      if (error is BackendException) {
        Error.throwWithStackTrace(error.withIssueId(issue.issueId), stack);
      }
      Error.throwWithStackTrace(issue, stack);
    }
  }
}
