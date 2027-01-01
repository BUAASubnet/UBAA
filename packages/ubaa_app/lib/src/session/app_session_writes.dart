import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart' show DiagnosticOperation;

import '../bridge/bridge_adapter.dart';
import '../bridge/bridge_exceptions.dart';
import '../controller/diagnostic_calls.dart';
import '../store/course_hub_store.dart';
import '../store/resource_keys.dart';
import '../store/resource_store.dart';
import '../write/cgyy_validation.dart';
import '../write/ygdk_validation.dart';

/// 领域直接写入能力（无两阶段 WriteIntent / OutcomeUnknown）。
mixin AppSessionWrites {
  ValueListenable<bool> get offline;
  final _writes = <Future<void>>{};

  Future<T> trackWrite<T>(Future<T> action) {
    final settled = action.then<void>((_) {}, onError: (Object _) {});
    _writes.add(settled);
    unawaited(settled.whenComplete(() => _writes.remove(settled)));
    return action;
  }

  Future<void> drainWrites() => Future.wait(_writes);

  @protected
  BridgeSessionClient requireActiveWriteClient();

  @protected
  Future<T> runService<T>(
    DiagnosticOperation operation,
    Future<T> Function(BridgeSessionClient client) call,
  );

  @protected
  ResourceStore get writeStore;

  @protected
  void markMutationCommitted(FeatureId? feature);

  Future<ActionResult> _write(
    WriteOperation operation,
    Future<ActionResult> Function() send,
  ) {
    final generation = writeStore.sessionGeneration;
    return trackWrite(
      writeStore.diagnostics.observeWrite(
        operation,
        send,
        telemetry: writeStore.telemetry,
        isCurrent: () =>
            !writeStore.isDisposed &&
            generation == writeStore.sessionGeneration,
      ),
    );
  }

  Future<ActionResult> bykcSelectCourse(BykcSelectAction action) async {
    final client = requireActiveWriteClient();
    final res = await _write(
      WriteOperation.bykcSelectCourse,
      () => client.bykcSelectCourse(action.courseId),
    );
    if (res.success) {
      markMutationCommitted(res.operation.feature);
      unawaited(
        writeStore.refreshCoreSlot(
          CoreSlotId.bykcChosen,
          supersedeInFlight: true,
          userInitiated: false,
        ),
      );
      writeStore.invalidateDynamicMatching('bykc');
    }
    return res;
  }

  Future<ActionResult> bykcDeselectCourse(BykcDeselectAction action) async {
    final client = requireActiveWriteClient();
    final res = await _write(
      WriteOperation.bykcDeselectCourse,
      () => client.bykcDeselectCourse(action.courseId),
    );
    if (res.success) {
      markMutationCommitted(res.operation.feature);
      unawaited(
        writeStore.refreshCoreSlot(
          CoreSlotId.bykcChosen,
          supersedeInFlight: true,
          userInitiated: false,
        ),
      );
      writeStore.invalidateDynamicMatching('bykc');
    }
    return res;
  }

  Future<ActionResult> bykcSignCourse(BykcSignAction action) async {
    if (!action.canSubmit) {
      throw const BackendException(UbaaErrorCode.invalidInput);
    }
    final client = requireActiveWriteClient();
    final res = await _write(
      WriteOperation.bykcSignCourse,
      () => client.bykcSignCourse(courseId: action.courseId, kind: action.kind),
    );
    if (res.success) {
      markMutationCommitted(res.operation.feature);
      unawaited(
        writeStore.refreshCoreSlot(
          CoreSlotId.bykcChosen,
          supersedeInFlight: true,
          userInitiated: false,
        ),
      );
      writeStore.invalidateDynamicMatching('bykc');
    }
    return res;
  }

  ScannedSigninQr parseSigninScanQr(String raw) =>
      requireActiveWriteClient().parseSigninScanQr(raw);

  Future<ActionResult> libbookReserve(LibbookReserveAction action) async {
    final res = await _write(
      WriteOperation.libbookReserve,
      () => requireActiveWriteClient().libbookReserve(action),
    );
    if (res.success) {
      markMutationCommitted(res.operation.feature);
      writeStore.invalidateDynamicMatching('libbook');
    }
    return res;
  }

  Future<ActionResult> libbookCancelBooking(LibbookCancelAction action) async {
    final res = await _write(
      WriteOperation.libbookCancelBooking,
      () => requireActiveWriteClient().libbookCancelBooking(action),
    );
    if (res.success) {
      markMutationCommitted(res.operation.feature);
      writeStore.invalidateDynamicMatching('libbook');
    }
    return res;
  }

  Future<ActionResult> libraryLoanRenew(
    LibraryLoanRenewRequest request, {
    ConnectionMode? expectedRoute,
  }) async {
    final client = requireActiveWriteClient();
    final ActionResult res;
    try {
      res = await _write(
        WriteOperation.libraryLoanRenew,
        () => client.libraryLoanRenew(request, expectedRoute: expectedRoute),
      );
    } on BackendException catch (error) {
      if (error.code == UbaaErrorCode.outcomeUnknown &&
          identical(client, writeStore.activeBridgeClient)) {
        writeStore.invalidateDynamicMatching('library_loans');
      }
      rethrow;
    }
    if (res.success && identical(client, writeStore.activeBridgeClient)) {
      writeStore.campusMetrics.markStale();
      if (writeStore.campusMetrics.isVisible) {
        unawaited(
          writeStore.refreshCoreSlot(
            CoreSlotId.campusMetrics,
            supersedeInFlight: true,
            userInitiated: false,
          ),
        );
      }
      writeStore.invalidateDynamicMatching('library_loans');
    }
    return res;
  }

  Future<ReadResult<String>> fetchSigninQr(String courseId, Duration offset) =>
      requireActiveWriteClient().signinQr(
        courseId,
        offsetMs: offset.inMilliseconds,
      );

  Future<BykcCourseImage> fetchBykcCourseImage(String src) =>
      requireActiveWriteClient().bykcCourseImage(src);

  Future<bool> checkSigninSigned(String courseId) async {
    await writeStore.refreshCoreSlot(
      CoreSlotId.signinToday,
      userInitiated: false,
      preferSilentWhenEmpty: true,
      forceRefresh: !writeStore.signinToday.value.isBusy,
    );
    final slot = writeStore.signinToday.value;
    if (slot.issue != null) throw slot.issue!;
    final courses = slot.data?.data ?? const <SigninClass>[];
    for (final course in courses) {
      if (course.courseId == courseId) {
        if (course.signStatus == 1) {
          writeStore.invalidateDynamicMatching('signin');
          return true;
        }
        return false;
      }
    }
    return false;
  }

  Future<ReadResult<CgyyPurposeTypes>> fetchCgyyPurposes({
    bool forceRefresh = false,
  }) => requireActiveWriteClient().cgyyPurposeTypes(forceRefresh: forceRefresh);

  Future<CgyyLockDisplaySession> openCgyyLockDisplay() =>
      requireActiveWriteClient().openCgyyLockDisplay();

  Future<void> importScheduleTerm(String termCode) async {
    requireActiveWriteClient();
    await writeStore.refreshCoreSlot(
      CoreSlotId.importedSchedule,
      scopeKey: termCode.trim(),
      supersedeInFlight: true,
    );
    final slot = writeStore.importedSchedule.value;
    if (slot.issue != null) throw slot.issue!;
  }

  Future<ActionResult> ygdkSubmit(YgdkSubmitInput input) async {
    final res = await _write(
      WriteOperation.ygdkSubmit,
      () =>
          requireActiveWriteClient().ygdkSubmit(validateYgdkSubmitInput(input)),
    );
    if (res.success) {
      markMutationCommitted(res.operation.feature);
      unawaited(
        writeStore.refreshCoreSlot(
          CoreSlotId.ygdk,
          supersedeInFlight: true,
          userInitiated: false,
        ),
      );
      writeStore.invalidateDynamicMatching('ygdk');
    }
    return res;
  }

  Future<ActionResult> cgyySubmitReservation(
    CgyySubmitInput input, {
    ConnectionMode? expectedRoute,
  }) async {
    final res = await _write(
      WriteOperation.cgyySubmitReservation,
      () => requireActiveWriteClient().cgyySubmitReservation(
        validateCgyySubmitInput(input),
        expectedRoute: expectedRoute,
      ),
    );
    if (res.success) {
      markMutationCommitted(res.operation.feature);
      unawaited(
        writeStore.refreshCoreSlot(
          CoreSlotId.cgyyOrders,
          supersedeInFlight: true,
          userInitiated: false,
        ),
      );
      writeStore.invalidateDynamicMatching('cgyy');
    }
    return res;
  }

  Future<ActionResult> cgyyCancelOrder(CgyyCancelAction action) async {
    if (!action.hasCanonicalTarget) {
      throw const BackendException(UbaaErrorCode.invalidInput);
    }
    final res = await _write(
      WriteOperation.cgyyCancelOrder,
      () => requireActiveWriteClient().cgyyCancelOrder(action.targetOrderId!),
    );
    if (res.success) {
      markMutationCommitted(res.operation.feature);
      unawaited(
        writeStore.refreshCoreSlot(
          CoreSlotId.cgyyOrders,
          supersedeInFlight: true,
          userInitiated: false,
        ),
      );
      writeStore.invalidateDynamicMatching('cgyy');
    }
    return res;
  }

  Future<HangzhouCgyyCaptcha> hangzhouCgyyCaptcha() =>
      requireActiveWriteClient().hangzhouCgyyCaptcha();

  Future<ActionResult> hangzhouCgyySubmitReservation(
    HangzhouCgyySubmitInput input,
  ) async {
    final res = await _write(
      WriteOperation.hangzhouCgyySubmitReservation,
      () => requireActiveWriteClient().hangzhouCgyySubmitReservation(
        validateHangzhouCgyySubmitInput(input),
      ),
    );
    if (res.success) {
      markMutationCommitted(res.operation.feature);
      writeStore.invalidateDynamicMatching('hangzhou_cgyy');
    }
    return res;
  }

  Future<ActionResult> hangzhouCgyyCancelOrder(
    HangzhouCgyyCancelAction action, {
    required String reason,
  }) async {
    if (!action.isUsable) {
      throw const BackendException(UbaaErrorCode.invalidInput);
    }
    final res = await _write(
      WriteOperation.hangzhouCgyyCancelOrder,
      () => requireActiveWriteClient().hangzhouCgyyCancelOrder(
        orderId: action.orderId,
        reason: validateHangzhouCgyyCancelReason(reason),
      ),
    );
    if (res.success) {
      markMutationCommitted(res.operation.feature);
      writeStore.invalidateDynamicMatching('hangzhou_cgyy');
    }
    return res;
  }

  Future<ActionResult> evaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) async {
    final client = requireActiveWriteClient();
    final result = await _write(
      WriteOperation.evaluationSubmitCourses,
      () => client.evaluationSubmitCourses(targets),
    );
    final batch = result.evaluationResult;
    final changed =
        result.success ||
        batch?.outcomeUnknown == true ||
        batch?.items.any(
              (item) => item.outcome == EvaluationCourseOutcome.success,
            ) ==
            true;
    if (changed && identical(client, writeStore.activeBridgeClient)) {
      writeStore.evaluation.markStale();
      markMutationCommitted(FeatureId.evaluation);
    }
    return result;
  }

  Future<ActionResult> spocSubmitAssignment({
    required SpocSubmitAction action,
    required String path,
    required String name,
  }) async {
    final res = await _write(
      WriteOperation.spocSubmitAssignment,
      () => requireActiveWriteClient().spocSubmitAssignment(
        action: action,
        path: path,
        name: name,
      ),
    );
    if (res.success) {
      markMutationCommitted(res.operation.feature);
      unawaited(
        writeStore.refreshCoreSlot(
          CoreSlotId.spocAssignments,
          supersedeInFlight: true,
          userInitiated: false,
        ),
      );
      writeStore.invalidateDynamicMatching('spoc');
    }
    return res;
  }

  Future<void> ihomeSetReaction({
    required int id,
    required IhomeReaction reaction,
    required bool enabled,
    required ConnectionMode expectedRoute,
  }) async {
    await trackWrite(
      runService(
        DiagnosticOperation.ihomeReaction,
        (client) => client.ihomeSetReaction(
          id: id,
          reaction: reaction,
          enabled: enabled,
          expectedRoute: expectedRoute,
        ),
      ),
    );
  }

  Future<List<UiError?>> cloudPrintUpload({
    required List<PrintSource> files,
    required PrintOptions options,
  }) async {
    final res = await trackWrite(
      runService(
        DiagnosticOperation.cloudPrintUpload,
        (client) => client.cloudPrintUpload(files: files, options: options),
      ),
    );
    return res;
  }

  Future<List<UiError?>> cloudPrintDelete({
    required bool scans,
    required List<String> ids,
  }) async {
    final res = await trackWrite(
      runService(
        DiagnosticOperation.cloudPrintDelete,
        (client) => client.cloudPrintDelete(scans: scans, ids: ids),
      ),
    );
    return res;
  }

  Future<ActionResult> bhpanWrite(BhpanMutation request) async {
    final res = await _write(
      WriteOperation.bhpan,
      () => requireActiveWriteClient().bhpanWrite(request),
    );
    return res;
  }

  Future<ActionResult> bhpanUpload({
    required String parent,
    required String path,
    required String name,
  }) async {
    final res = await _write(
      WriteOperation.bhpan,
      () => requireActiveWriteClient().bhpanUpload(
        parent: parent,
        path: path,
        name: name,
      ),
    );
    return res;
  }

  Future<void> setCourseHubLink({
    required String term,
    required String courseId,
    required bool linked,
  }) async {
    if ((writeStore.activeTermCode ?? '').trim() == term.trim()) {
      await trackWrite(writeStore.setCourseHubJudgeLink('', courseId, linked));
      return;
    }
    await trackWrite(
      requireActiveWriteClient().setCourseHubLink(
        term: term,
        courseId: courseId,
        linked: linked,
      ),
    );
  }
}
