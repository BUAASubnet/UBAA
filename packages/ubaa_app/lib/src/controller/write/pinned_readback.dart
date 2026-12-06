import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import 'package:ubaa_app/src/contracts/backend.dart';
import 'package:ubaa_app/src/contracts/query.dart';
import '../state/state.dart';

(FeatureId, FeatureQuery) _pinnedReadbackTarget(
  WriteOperation operation,
  FeatureQuery? query,
) => switch (operation) {
  WriteOperation.bykcSelectCourse ||
  WriteOperation.bykcDeselectCourse ||
  WriteOperation.bykcSignCourse => (
    FeatureId.bykc,
    const FeatureQuery(view: FeatureQueryView.bykcChosenCourses),
  ),
  WriteOperation.signinPerform => (FeatureId.signin, const FeatureQuery()),
  WriteOperation.libbookReserve || WriteOperation.libbookCancelBooking => (
    FeatureId.libbook,
    query ?? libbookBookingsReadbackFirstPage,
  ),
  WriteOperation.cgyySubmitReservation => (
    FeatureId.cgyy,
    query ?? cgyyOrdersReadbackFirstPage,
  ),
  WriteOperation.hangzhouCgyySubmitReservation ||
  WriteOperation.hangzhouCgyyCancelOrder => (
    FeatureId.hangzhouCgyy,
    query ?? cgyyOrdersReadbackFirstPage,
  ),
  WriteOperation.ygdkSubmit ||
  WriteOperation.cgyyCancelOrder ||
  WriteOperation.evaluationSubmitCourses ||
  WriteOperation.libraryLoanRenew ||
  WriteOperation.bhpan ||
  WriteOperation.spocSubmitAssignment => throw const BackendException(
    UbaaErrorCode.invalidInput,
  ),
};

/// 固定原路线并复用统一快照回写；不重试提交、不改变全局路线偏好。
Future<void> controllerPinnedWriteReadback(
  ControllerState controller,
  WriteOperation operation,
  FeatureQuery? query,
  ConnectionMode route,
) async {
  // 借阅续借使用专用核对回调，把原路线读取结果直接交给页面；本路径只写
  // FeatureSnapshot，无法承载借阅页状态。其余写操作仍统一走下方快照回写。
  if (operation == WriteOperation.bhpan ||
      operation == WriteOperation.libraryLoanRenew)
    return;
  final backend = controller.internalBackend;
  if (backend is! PinnedWriteReadbackBackend) return;
  final (feature, readQuery) = _pinnedReadbackTarget(operation, query);
  final scope = controller.internalCaptureSessionScope();
  final generation = controller.internalNextFeatureGeneration(feature);
  controller.internalCacheLifecycle.invalidateReads();
  final context = controller.internalBeginFeatureRead(
    feature,
    generation,
    readQuery,
  );
  if (feature == FeatureId.signin)
    controller.internalBeginHomeDefault(feature, context);
  controller.internalNotify();
  if (!scope.isCurrent) return;
  try {
    final result = await (backend as PinnedWriteReadbackBackend)
        .readAfterWriteOnRoute(operation, route: route, query: readQuery);
    if (!scope.isCurrent) return;
    if (result.resolvedRoute != route)
      throw const BackendException(UbaaErrorCode.operationConflict);
    if (controller.internalApplyFeatureResultIfCurrent(
      feature,
      result,
      generation,
      scope.lifecycle,
    )) {
      if (feature == FeatureId.signin)
        controller.internalAcceptHomeDefault(feature, result, context);
      controller.internalNotify();
    }
  } on Object catch (error, stackTrace) {
    if (!scope.isCurrent ||
        !controller.internalIsFeatureLoadCurrent(
          feature,
          generation,
          scope.lifecycle,
          null,
        ))
      return;
    controller.internalSnapshots[feature] = FeatureSnapshot(
      feature: feature,
      status: FeatureLoadStatus.failure,
      readContext: FeatureReadContext(
        query: readQuery,
        requestRevision: generation,
      ),
      error: controller.internalRecordFailure(
        error,
        DiagnosticOperation.readback,
        stackTrace: stackTrace,
        feature: feature,
        writeOperation: operation,
      ),
      updatedAt: DateTime.now(),
    );
    if (feature == FeatureId.signin) {
      controller.internalAcceptHomeDefault(
        feature,
        FeatureResult.failure(controller.internalSnapshots[feature]!.error!),
        context,
      );
    }
    controller.internalNotify();
  }
}
