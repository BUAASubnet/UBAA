part of 'shell.dart';

extension UbaaShellWriteActions on _UbaaMainShellState {
  /// 宿主作用域提供的杭州预约能力接到本主壳的直接写入管线。
  HangzhouCgyyWriteCallbacks? get _hangzhouCgyyWrite {
    final callbacks = _hasWriteCommands ? _host.cgyyHangzhou : null;
    if (!identical(_lastHangzhouCallbacks, callbacks)) {
      _lastHangzhouCallbacks = callbacks;
      _hangzhouCallbacks = callbacks?.callbacks(_runDirectWrite);
    }
    return _hangzhouCallbacks;
  }

  BykcAgendaContext? get _bykcAgendaContext =>
      _host.agenda.service == null && _host.agenda.failure == null
      ? null
      : BykcAgendaContext(
          access: _host.agenda,
          route: ConnectionMode.direct,
          epoch: (_contentEpoch, _host.readCacheEpoch, _host.agendaEpoch),
        );

  Future<ActionResult?> _runBhpanWrite(
    BhpanMutation request, [
    BhpanWriteStyle style = const BhpanWriteStyle(),
  ]) async {
    final execute = _host.bhpanWrite;
    final service = _host.bhpanService;
    if (!_hasWriteCommands ||
        execute == null ||
        service == null ||
        _writeBusy) {
      return null;
    }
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
            identical(service, _host.bhpanService) &&
            _activeUtility == ShellUtility.bhpan,
      );
    } finally {
      if (mounted) _setDirectWriteActive(null);
    }
  }

  RepairAccess? get _repairAccess {
    final access = _host.repairAccess;
    if (!identical(_lastRepairAccess, access)) {
      _lastRepairAccess = access;
      _boundRepairAccess = access?.withRunWrite(_runRepairWrite);
    }
    return _boundRepairAccess;
  }

  Future<T> _runRepairWrite<T>(Future<T> Function() run) async {
    if (mounted) _setRepairWriteActive(true);
    try {
      return await run();
    } finally {
      if (mounted) _setRepairWriteActive(false);
    }
  }

  bool get _hasWriteCommands => _host.writesEnabled;

  bool get _hasYgdkSubmissionCapabilities =>
      _hasWriteCommands &&
      _host.ygdkSubmit != null &&
      _host.ygdkPickPhoto != null;

  bool get _writeBusy =>
      _directWriteActive != null ||
      _bykcWriteActive != null ||
      _repairWriteActive;

  Future<void> _startBykcWrite(
    WriteOperation operation,
    int courseId, {
    Future<bool> Function()? refreshAfterWrite,
  }) => _bykcWriter.run(
    context: context,
    operation: operation,
    courseId: courseId,
    writeBusy: _writeBusy,
    writesEnabled: _hasWriteCommands,
    execute: _host.bykcCourseAction,
    refreshAfterWrite: refreshAfterWrite,
    setActive: _setBykcWriteActive,
    isAlive: () => mounted,
  );

  Future<void> _startBykcSignWrite(BykcSignAction action) async {
    final execute = _host.bykcSign;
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
    final execute = _host.cgyyCancel;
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
    final execute = _host.libbookReserve;
    if (execute == null) return;
    await _runDirectWrite(
      action: () => execute(action),
      failureMessage: '预约失败，请刷新后重试',
      operation: action.operation,
    );
  }

  Future<void> _startLibbookCancelWrite(LibbookCancelAction action) async {
    final execute = _host.libbookCancel;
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
    final execute = _host.libraryLoanRenew;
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
    final execute = evaluationSubmitWithFeedback(_host.evaluationSubmit);
    if (execute == null || targets.isEmpty) return Future.value();
    return _runDirectWrite(
      action: () => execute(targets),
      failureMessage: '未收到评教结果，请刷新课程后核对，勿重复提交',
      operation: WriteOperation.evaluationSubmitCourses,
      confirmFirst: () => uiConfirmIrreversible(
        context,
        title: targets.length == 1 ? '提交评教？' : '一键提交 ${targets.length} 门评教？',
        message: '将按默认好评方案自动填写并提交，提交后不可修改。',
        action: '确认提交',
      ),
    );
  }

  Future<void> _startYgdkSubmitWrite(YgdkSubmitInput input) async {
    final execute = _host.ygdkSubmit;
    if (!_hasYgdkSubmissionCapabilities || execute == null) return;
    await _runDirectWrite(
      action: () => execute(input),
      failureMessage: '打卡失败，请重试',
      operation: WriteOperation.ygdkSubmit,
    );
  }

  Future<void> _startSpocSubmitWrite(SpocSubmitInput input) async {
    final execute = _host.spocSubmit;
    if (!_hasWriteCommands || execute == null) return;
    await _runDirectWrite(
      action: () => execute(input.action, input.file.path, input.file.name),
      failureMessage: '作业提交失败，请重试',
      operation: WriteOperation.spocSubmitAssignment,
    );
  }

  Future<void> _startCgyySubmitWrite(CgyySubmitInput input) async {
    final execute = _host.cgyySubmit;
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
    if (confirmFirst != null) {
      if (!await confirmFirst() || !mounted || _writeBusy) {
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
    if (!mounted) {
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
      final refresh = _readAfterWrite(operation, unknown ? issue : null);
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
    UiError? unknown,
  ) async {
    try {
      if (unknown != null &&
          (operation == WriteOperation.libbookReserve ||
              operation == WriteOperation.libbookCancelBooking)) {
        await _host.store?.reconcileAfterWrite('libbook');
        return;
      }
      await _host.onWriteCompleted?.call(operation);
    } on Object catch (error) {
      if (!mounted) return;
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
