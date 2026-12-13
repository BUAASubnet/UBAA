part of 'shell.dart';

extension UbaaShellWriteActions on _UbaaMainShellState {
  /// 宿主作用域提供的杭州预约能力接到本主壳的直接写入管线。
  HangzhouCgyyWriteCallbacks? get _hangzhouCgyyWrite {
    final callbacks = _hasWriteCommands
        ? widget.details.cgyyAccess.hangzhou
        : null;
    if (!identical(_lastHangzhouCallbacks, callbacks)) {
      _lastHangzhouCallbacks = callbacks;
      _hangzhouCallbacks = callbacks?.callbacks(_runDirectWrite);
    }
    return _hangzhouCallbacks;
  }

  BykcAgendaContext? get _bykcAgendaContext =>
      widget.details.agenda.service == null &&
          widget.details.agenda.failure == null
      ? null
      : BykcAgendaContext(
          access: widget.details.agenda,
          route: ConnectionMode.direct,
          epoch: (
            _contentEpoch,
            widget.cache.readCacheEpoch,
            widget.reads.agendaEpoch,
          ),
        );

  Future<ActionResult?> _runBhpanWrite(
    BhpanMutation request, [
    BhpanWriteStyle style = const BhpanWriteStyle(),
  ]) async {
    final execute = widget.write.onBhpanWrite;
    final service = widget.files.bhpanService;
    if (!_hasWriteCommands ||
        execute == null ||
        service == null ||
        _writeBusy) {
      return null;
    }
    final generation = _accountGeneration;
    _setDirectWriteActive(WriteOperation.bhpan);
    try {
      return await runBhpanWriteFlow(
        context: context,
        request: request,
        style: style,
        generation: _bhpanModalScope,
        execute: execute,
        isCurrent: () =>
            mounted &&
            generation == _accountGeneration &&
            identical(service, widget.files.bhpanService) &&
            _utilityPage == '云盘',
      );
    } finally {
      if (mounted) _setDirectWriteActive(null);
    }
  }

  bool get _hasWriteCommands => widget.write.enabled;

  bool get _hasYgdkSubmissionCapabilities =>
      _hasWriteCommands &&
      widget.details.ygdkAccess.submit != null &&
      widget.details.ygdkAccess.pickPhoto != null;

  bool get _writeBusy => _directWriteActive != null || _bykcWriteActive != null;

  Future<void> _startBykcWrite(WriteOperation operation, int courseId) async {
    final action = widget.details.onBykcCourseAction;
    if (_writeBusy ||
        !_hasWriteCommands ||
        action == null ||
        courseId <= 0 ||
        !const {
          WriteOperation.bykcSelectCourse,
          WriteOperation.bykcDeselectCourse,
        }.contains(operation)) {
      return;
    }
    if (operation == WriteOperation.bykcDeselectCourse &&
        !await uiConfirmIrreversible(
          context,
          title: '退选这门课程？',
          message: '退选后名额可能被他人选走，无法保证再次选上。',
          action: '确认退选',
          danger: true,
        )) {
      return;
    }
    if (!mounted || _writeBusy) return;
    final generation = _accountGeneration;
    final page = _readPageKeys[FeatureId.bykc]?.currentState;
    var attempted = false;
    ActionResult? result;
    String? failure;
    Object? failureDetails;
    _setBykcWriteActive((operation, courseId));
    page?.beginBykcCourseWrite();
    try {
      attempted = true;
      result = await action(operation, courseId);
    } on Object catch (error) {
      if (mounted && generation == _accountGeneration) {
        failure = UbaaFeedback.writeFailure(error, '提交失败，请刷新后重试', attempted);
        failureDetails = error;
      }
    } finally {
      try {
        if (mounted && generation == _accountGeneration) {
          final refreshed = await page?.finishBykcCourseWrite(
            refresh:
                attempted &&
                (result?.success == true ||
                    failureDetails is UiError &&
                        failureDetails.action == UiErrorAction.verify),
          );
          if (mounted && generation == _accountGeneration) {
            if (failure != null) {
              UbaaFeedback.showWarning(context, failure, failureDetails);
            } else if (result != null) {
              final label = operation == WriteOperation.bykcSelectCourse
                  ? '选课'
                  : '退选';
              UbaaFeedback.show(
                context,
                result.success
                    ? (refreshed == true ? '$label成功' : '$label成功，列表暂未更新')
                    : result.message,
                error: result.issue,
                kind: result.success && refreshed == true
                    ? UbaaFeedbackKind.success
                    : result.success
                    ? UbaaFeedbackKind.warning
                    : UbaaFeedbackKind.error,
              );
            }
          }
        }
      } on Object {
        if (mounted && generation == _accountGeneration) {
          UbaaFeedback.show(
            context,
            '列表暂未更新，请刷新后查看',
            kind: UbaaFeedbackKind.warning,
          );
        }
      } finally {
        if (mounted) _setBykcWriteActive(null);
      }
    }
  }

  Future<void> _startBykcSignWrite(BykcSignAction action) async {
    final execute = widget.details.onBykcSign;
    if (execute == null || !action.canSubmit) return;
    await _runDirectWrite(
      action: () => execute(action),
      failureMessage: action.kind == BykcSignKind.signOut
          ? '下课失败，请刷新后重试'
          : '提交失败，请刷新后重试',
      operation: action.operation,
    );
  }

  Future<void> _startCgyyCancelWrite(CgyyCancelAction action) async {
    final execute = widget.details.cgyyAccess.cancel;
    if (execute == null || _writeBusy) return;
    await _runDirectWrite(
      action: () => execute(action),
      failureMessage: '取消失败，请刷新后重试',
      operation: action.operation,
      confirmFirst: () => uiConfirmCancelReservation(
        context,
        title: '取消这条研讨室预约？',
        message: WriteConsequences.venueCancel,
      ),
    );
  }

  Future<void> _startLibbookReserveWrite(LibbookReserveAction action) async {
    final execute = widget.loans.libbookAccess.reserve;
    if (execute == null) return;
    await _runDirectWrite(
      action: () => execute(action),
      failureMessage: '预约失败，请刷新后重试',
      operation: action.operation,
    );
  }

  Future<void> _startLibbookCancelWrite(LibbookCancelAction action) async {
    final execute = widget.loans.libbookAccess.cancel;
    if (execute == null || _writeBusy) return;
    await _runDirectWrite(
      action: () => execute(action),
      failureMessage: '取消失败，请刷新后重试',
      operation: action.operation,
      confirmFirst: () => uiConfirmCancelReservation(
        context,
        title: '取消这个座位预约？',
        message: WriteConsequences.seatCancel,
      ),
    );
  }

  Future<ActionResult?> _startLibraryLoanRenewWrite(
    LibraryLoanRenewRequest request,
  ) {
    final execute = widget.loans.onLibraryLoanRenew;
    if (execute == null) return Future.value();
    return _runDirectWrite(
      action: () => execute(request),
      failureMessage: '续借失败，请刷新后重试',
      operation: WriteOperation.libraryLoanRenew,
      confirmFirst: () => uiConfirmIrreversible(
        context,
        title: '续借这本书？',
        message: WriteConsequences.loanRenew,
        action: '确认续借',
      ),
      showResult: false,
    );
  }

  Future<ActionResult?> _startEvaluation(List<EvaluationSubmitTarget> targets) {
    final execute = widget.details.evaluationAccess.submitWithFeedback;
    if (execute == null || targets.isEmpty) return Future.value();
    return _runDirectWrite(
      action: () => execute(targets),
      failureMessage: '未收到评教结果，请刷新课程后核对，勿重复提交',
      operation: WriteOperation.evaluationSubmitCourses,
      confirmFirst: () => uiConfirmIrreversible(
        context,
        title: targets.length == 1 ? '提交评教？' : '提交 ${targets.length} 门课程的评教？',
        message: '评教提交后不可修改。',
        action: '确认提交',
      ),
    );
  }

  Future<void> _startYgdkSubmitWrite(YgdkSubmitInput input) async {
    final execute = widget.details.ygdkAccess.submit;
    if (!_hasYgdkSubmissionCapabilities || execute == null) return;
    await _runDirectWrite(
      action: () => execute(input),
      failureMessage: '打卡失败，请重试',
      operation: WriteOperation.ygdkSubmit,
    );
  }

  Future<void> _startSpocSubmitWrite(SpocSubmitInput input) async {
    final execute = widget.details.assignmentAccess.submit;
    if (!_hasWriteCommands || execute == null) return;
    await _runDirectWrite(
      action: () => execute(input.action, input.file.path, input.file.name),
      failureMessage: '作业提交失败，请重试',
      operation: WriteOperation.spocSubmitAssignment,
    );
  }

  Future<void> _startCgyySubmitWrite(CgyySubmitInput input) async {
    final execute = widget.details.cgyyAccess.submit;
    if (execute == null) return;
    await _runDirectWrite(
      action: () => execute(input),
      failureMessage: '预约失败，请重试',
      operation: WriteOperation.cgyySubmitReservation,
      awaitCompletion: false,
    );
  }

  /// 前端确认 + 直接提交 + 重入保护，不再使用两段式 Intent/Readback。
  Future<ActionResult?> _runDirectWrite({
    required Future<ActionResult> Function() action,
    required String failureMessage,
    required WriteOperation operation,
    Future<bool> Function()? confirmFirst,
    bool showResult = true,
    bool awaitCompletion = true,
  }) async {
    if (!_hasWriteCommands || _writeBusy) {
      return null;
    }
    final generation = _accountGeneration;
    if (confirmFirst != null) {
      if (!await confirmFirst() ||
          !mounted ||
          generation != _accountGeneration ||
          _writeBusy) {
        return null;
      }
    }
    ActionResult? result;
    String? failure;
    Object? failureDetails;
    _setDirectWriteActive(operation);
    try {
      result = await action();
    } on Object catch (error) {
      failure = error is UiError ? error.message : failureMessage;
      failureDetails = error;
    } finally {
      if (mounted) _setDirectWriteActive(null);
    }
    if (!mounted || generation != _accountGeneration) {
      return null;
    }
    if (operation == WriteOperation.libraryLoanRenew &&
        failureDetails is UiError &&
        failureDetails.code == UbaaErrorCode.outcomeUnknown) {
      throw failureDetails;
    }
    final issue = failureDetails is UiError ? failureDetails : result?.issue;
    final unknown = issue?.action == UiErrorAction.verify;
    if (failure != null) {
      UbaaFeedback.showWarning(context, failure, failureDetails);
    } else if (result != null && showResult) {
      UbaaFeedback.showActionResult(context, result);
    }
    if (operation != WriteOperation.libraryLoanRenew &&
        (result?.success == true ||
            (unknown && operation != WriteOperation.evaluationSubmitCourses))) {
      final refresh = _readAfterWrite(
        operation,
        generation,
        unknown ? issue : null,
      );
      if (awaitCompletion) {
        await refresh;
      } else {
        unawaited(refresh);
      }
    }
    return result;
  }

  Future<void> _readAfterWrite(
    WriteOperation operation,
    int generation,
    UiError? unknown,
  ) async {
    try {
      await widget.write.onWriteCompleted?.call(operation);
    } on Object catch (error) {
      if (!mounted || generation != _accountGeneration) return;
      UbaaFeedback.markReadback(context, operation, error, unknown);
      if (unknown != null) return;
      UbaaFeedback.showWarning(
        context,
        '${operation.title}已成功，当前状态未更新，请刷新查看',
        error,
      );
    }
  }
}
