import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart'
    show DiagnosticOperation, DiagnosticHistory;

import '../bridge/bridge_adapter.dart';
import '../controller/diagnostic_calls.dart';
import '../controller/error_mapper.dart';
import '../store/resource_keys.dart';
import 'authenticated_session.dart';

extension FeatureActions on AuthenticatedSession {
  Future<T> _cacheCall<T>(Future<T> Function() call) async {
    final watch = Stopwatch()..start();
    try {
      return await call();
    } on Object catch (error, stack) {
      if (!isActive) rethrow;
      throw diagnostics.capture(
        DiagnosticOperation.cache,
        error,
        stack,
        elapsed: watch.elapsed,
      );
    }
  }

  Future<BridgeCacheUsage> cacheUsage() {
    checkCurrent();
    return _cacheCall(client.cacheUsage);
  }

  Future<CacheClearOutcome> clearBusinessCache() async {
    checkCurrent();
    final outcome = await trackWrite(_cacheCall(client.clearBusinessCache));
    if (!isActive) return outcome;
    if (outcome.maintenanceError case final failure?) {
      diagnostics.capture(
        DiagnosticOperation.cache,
        failure,
        StackTrace.current,
      );
    }
    store.clearBusinessSlots();
    return outcome;
  }

  Future<T> guard<T>(
    Future<T> Function() run, {
    DiagnosticOperation operation = DiagnosticOperation.writeCommit,
    bool background = false,
  }) async {
    if (!isActive)
      throw UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
    final watch = Stopwatch()..start();
    final observeServiceRead =
        operation == DiagnosticOperation.signinQr ||
        operation == DiagnosticOperation.cgyyLock;
    try {
      final result = await run();
      if (isActive && observeServiceRead) {
        store.telemetry?.serviceRead(
          operation,
          watch.elapsed,
          data: result ?? true,
        );
      }
      return result;
    } on Object catch (error, stack) {
      if (!isActive) {
        throw UbaaErrorMapper.fromCode(UbaaErrorCode.operationConflict);
      }
      final elapsed = watch.elapsed;
      final issue = diagnostics.capture(
        operation,
        error,
        stack,
        elapsed: elapsed,
        background: background,
      );
      if (observeServiceRead) {
        store.telemetry?.serviceRead(
          operation,
          elapsed,
          error: issue,
          cause: error,
          stack: stack,
        );
      }
      reportSchoolError(issue);
      Error.throwWithStackTrace(issue, stack);
    }
  }

  Future<ActionResult> commitScan(SigninScanHandle handle, String qr) async {
    const write = WriteOperation.signinCommitScan;
    final ActionResult result;
    try {
      result = await trackWrite(
        diagnostics.observeWrite(
          write,
          () => handle.commit(qr),
          telemetry: store.telemetry,
          isCurrent: () => isActive,
        ),
      );
    } on Object catch (error) {
      if (!isActive) rethrow;
      final issue = UbaaErrorMapper.fromObject(error);
      if (issue.action != UiErrorAction.verify) rethrow;
      await _readScanStatus(issue);
      throw issue;
    }
    if (!result.success) {
      final issue = result.issue!;
      if (issue.code != UbaaErrorCode.businessRejected) return result;
      return result.withIssue(
        issue.withPresentation(
          title: '扫码签到未完成',
          message: '学校未确认签到成功，请先刷新每日课程，核对签到状态。',
        ),
      );
    }
    final issue = await _readScanStatus(null);
    return issue == null ? result : result.withIssue(issue);
  }

  Future<UiError?> _readScanStatus(UiError? original) async {
    await store.refreshCoreSlot(CoreSlotId.signinToday, userInitiated: false);
    checkCurrent();
    store.invalidateDynamicMatching('signin');
    final state = store.signinToday.value;
    final issue = state.issue ?? state.data?.partialError;
    if (issue != null) {
      diagnostics.markReadback(
        WriteOperation.signinCommitScan,
        issue,
        original,
      );
    }
    return issue;
  }

  Future<ReadResult<List<Term>>> loadExamTerms(bool forceRefresh) async {
    await store.refreshCoreSlot(
      CoreSlotId.examTerms,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = store.examTerms.value;
    if (slot.issue != null) throw slot.issue!;
    return slot.data ?? const ReadResult<List<Term>>(data: <Term>[]);
  }

  Future<ReadResult<List<Term>>> loadTerms(
    CoreSlotId id,
    bool forceRefresh,
  ) async {
    await store.refreshCoreSlot(
      id,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = store.coreSlot(id).value;
    if (slot.issue != null) throw slot.issue!;
    return slot.data as ReadResult<List<Term>>? ??
        const ReadResult<List<Term>>(data: <Term>[]);
  }

  Future<ReadResult<List<Week>>> loadScheduleWeeks(
    String termCode,
    bool forceRefresh,
  ) async {
    final trimmed = termCode.trim();
    if (trimmed.isNotEmpty) {
      final key = ScheduleWeeksKey(trimmed);
      await store.refreshDynamicSlot<ReadResult<List<Week>>>(
        key,
        userInitiated: forceRefresh,
        forceRefresh: forceRefresh,
      );
      final slot = store.dynamicSlot<ReadResult<List<Week>>>(key).value;
      if (slot.issue != null) throw slot.issue!;
      return slot.data ?? const ReadResult<List<Week>>(data: <Week>[]);
    }
    await store.refreshCoreSlot(
      CoreSlotId.scheduleWeeks,
      userInitiated: forceRefresh,
      forceRefresh: forceRefresh,
    );
    final slot = store.scheduleWeeks.value;
    if (slot.issue != null) throw slot.issue!;
    return slot.data ?? const ReadResult<List<Week>>(data: <Week>[]);
  }

  Future<ActionResult> changeBykcCourse(
    WriteOperation operation,
    int courseId,
  ) => operation == WriteOperation.bykcSelectCourse
      ? bykcSelectCourse(
          BykcSelectAction(
            courseId: courseId,
            eligibility: ActionEligibility.allowed,
          ),
        )
      : bykcDeselectCourse(
          BykcDeselectAction(
            courseId: courseId,
            eligibility: ActionEligibility.allowed,
          ),
        );

  Future<ActionResult> submitEvaluations(
    List<EvaluationSubmitTarget> targets,
  ) async {
    evaluationSubmitProgress.value = EvaluationSubmitProgress(
      completed: 0,
      total: targets.length,
    );
    try {
      final result = await evaluationSubmitCourses(targets);
      if (result.evaluationResult?.stoppedForUpdate == true) {
        reportSchoolError(
          UbaaErrorMapper.fromCode(UbaaErrorCode.updateRequired),
        );
      }
      return result;
    } finally {
      if (isActive) {
        evaluationSubmitProgress.value = null;
      }
    }
  }
}
