import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart' as rust show SpocSubmitAction;
import 'package:ubaa_bindings/ubaa_bindings.dart' hide SpocSubmitAction;
import 'package:ubaa_app/domain.dart';

import '../controller/error_mapper.dart';
import 'bhpan/projection.dart';
import 'bridge_adapter.dart';
import 'bridge_exceptions.dart';
import 'features/bhpan_cloud_print.dart';
import 'features/campus_ihome_finance.dart' show bridgeSetIhomeReaction;
import 'live_bridge_mappers.dart';
import 'support/mapping.dart';

export 'features/bhpan_cloud_print.dart' show mapBhpanWrite;

/// 为写操作提供当前会话的原生客户端。
abstract base class LiveBridgeWriteClient {
  LiveBridgeWriteClient(this._writeClient);

  final BridgeClient _writeClient;
}

base mixin LiveBridgeWrites on LiveBridgeWriteClient
    implements BridgeSessionClient {
  @override
  Future<ActionResult> bykcSelectCourse(int courseId) => executeLiveWrite(
    WriteOperation.bykcSelectCourse,
    () => _writeClient.bykcSelectCourse(
      request: BridgeBykcCourseRequest(courseId: courseId),
    ),
  );

  @override
  Future<ActionResult> bykcDeselectCourse(int courseId) => executeLiveWrite(
    WriteOperation.bykcDeselectCourse,
    () => _writeClient.bykcDeselectCourse(
      request: BridgeBykcCourseRequest(courseId: courseId),
    ),
  );

  @override
  Future<ActionResult> bykcSignCourse({
    required int courseId,
    required BykcSignKind kind,
    double? lat,
    double? lng,
  }) => executeLiveWrite(
    WriteOperation.bykcSignCourse,
    () => _writeClient.bykcSignCourse(
      request: BykcSignRequest(
        courseId: courseId,
        lat: lat,
        lng: lng,
        signType: kind.signType,
      ),
    ),
  );

  @override
  ScannedSigninQr parseSigninScanQr(String raw) {
    try {
      return BridgeClient.parseSigninScanQr(raw: raw);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<SigninScanHandle> prepareSigninScan() async {
    try {
      final prep = await _writeClient.prepareSigninScan();
      return LiveSigninScanHandle(_writeClient, prep);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<ActionResult> libbookReserve(LibbookReserveAction action) =>
      executeLiveWrite(
        WriteOperation.libbookReserve,
        () => _writeClient.libbookReserve(
          request: LibBookReserveRequest(
            areaId: action.areaId,
            seatId: action.seatId,
            day: action.day,
            segment: action.segment,
            startTime: action.startTime,
            endTime: action.endTime,
          ),
        ),
      );

  @override
  Future<ActionResult> libbookCancelBooking(LibbookCancelAction action) =>
      executeLiveWrite(
        WriteOperation.libbookCancelBooking,
        () => _writeClient.libbookCancelBooking(
          request: LibBookCancelRequest(
            bookingId: action.bookingId,
            page: action.page,
            limit: action.limit,
          ),
        ),
      );

  @override
  Future<ActionResult> libraryLoanRenew(
    LibraryLoanRenewRequest request, {
    ConnectionMode? expectedRoute,
  }) => executeLiveWrite(
    WriteOperation.libraryLoanRenew,
    () => _writeClient.libraryLoanRenew(
      request: request,
      expectedRoute: expectedRoute,
    ),
  );

  @override
  Future<ActionResult> ygdkSubmit(YgdkSubmitInput input) async {
    try {
      final (action, receipt) = await _writeClient.ygdkSubmit(
        request: mapYgdkSubmitRequest(input),
      );
      return mapBridgeActionResult(
        WriteOperation.ygdkSubmit,
        action,
        ygdkReceipt: receipt == null
            ? null
            : YgdkSubmitReceipt(recordId: receipt.recordId),
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<ActionResult> cgyySubmitReservation(
    CgyySubmitInput input, {
    ConnectionMode? expectedRoute,
  }) async {
    try {
      final (action, receipt) = await _writeClient.cgyySubmitReservation(
        request: mapCgyySubmitRequest(input),
        expectedRoute: expectedRoute,
      );
      return mapBridgeActionResult(
        WriteOperation.cgyySubmitReservation,
        action,
        cgyyReceipt: receipt,
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<ActionResult> cgyyCancelOrder(int orderId) => executeLiveWrite(
    WriteOperation.cgyyCancelOrder,
    () => _writeClient.cgyyCancelOrder(
      request: CgyyCancelOrderRequest(orderId: orderId),
    ),
  );

  @override
  Future<HangzhouCgyyCaptcha> hangzhouCgyyCaptcha() async {
    try {
      final (data, _) = await _writeClient.hangzhouCgyyCaptcha();
      return HangzhouCgyyCaptcha(
        challengeId: data.challengeId,
        originalImage: data.originalImage,
        jigsawImage: data.jigsawImage,
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<ActionResult> hangzhouCgyySubmitReservation(
    HangzhouCgyySubmitInput input,
  ) async {
    try {
      final (action, receipt) = await _writeClient
          .hangzhouCgyySubmitReservation(
            request: mapHangzhouCgyyRequest(input),
          );
      return mapBridgeActionResult(
        WriteOperation.hangzhouCgyySubmitReservation,
        action,
        hangzhouReceipt: receipt,
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<ActionResult> hangzhouCgyyCancelOrder({
    required int orderId,
    required String reason,
  }) => executeLiveWrite(
    WriteOperation.hangzhouCgyyCancelOrder,
    () => _writeClient.hangzhouCgyyCancelOrder(
      request: HangzhouCgyyCancelRequest(orderId: orderId, reason: reason),
    ),
  );

  @override
  Future<ActionResult> evaluationSubmitCourses(
    List<EvaluationSubmitTarget> targets,
  ) async {
    try {
      final (action, batch) = await _writeClient.evaluationSubmitCourses(
        request: EvaluationSubmitCoursesRequest(targets: targets),
      );
      return mapBridgeActionResult(
        WriteOperation.evaluationSubmitCourses,
        action,
        evaluationResult: EvaluationBatchResult(
          success: batch.success,
          outcomeUnknown: batch.outcomeUnknown,
          stoppedForUpdate: batch.stoppedForUpdate,
          items: List<EvaluationCourseResult>.unmodifiable(batch.items),
        ),
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<ActionResult> spocSubmitAssignment({
    required SpocSubmitAction action,
    required String path,
    required String name,
  }) async {
    final transfer = BridgeBhpanTransfer();
    try {
      final receipt = await _writeClient.spocSubmitAssignment(
        action: rust.SpocSubmitAction(
          assignmentId: action.assignmentId,
          courseId: action.courseId,
          allowedExtensions: action.allowedExtensions,
          maxSubmissions: action.maxSubmissions,
          dueTime: action.dueTime,
          lateSubmissionDeadline: action.lateSubmissionDeadline,
        ),
        path: path,
        name: name,
        transfer: transfer,
      );
      return ActionResult(
        operation: WriteOperation.spocSubmitAssignment,
        success: true,
        message: '提交成功',
        spocReceipt: receipt,
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    } finally {
      transfer.dispose();
    }
  }

  @override
  Future<void> ihomeSetReaction({
    required int id,
    required IhomeReaction reaction,
    required bool enabled,
    required ConnectionMode expectedRoute,
  }) async {
    try {
      await bridgeSetIhomeReaction(
        _writeClient,
        id,
        reaction,
        enabled,
        expectedRoute,
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<List<UiError?>> cloudPrintUpload({
    required List<PrintSource> files,
    required PrintOptions options,
  }) async {
    try {
      final raw = await _writeClient.cloudPrintUpload(
        files: [
          for (final f in files) BridgePrintFile(path: f.path, name: f.name),
        ],
        options: BridgePrintOptions(
          color: options.color,
          paper: BridgePrintPaper.values[options.paper.index],
          duplex: BridgePrintDuplex.values[options.duplex.index],
          copies: options.copies,
          fromPage: options.from,
          toPage: options.to,
        ),
      );
      return mapCloudPrintErrors(raw);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<List<UiError?>> cloudPrintDelete({
    required bool scans,
    required List<String> ids,
  }) async {
    try {
      return mapCloudPrintErrors(
        await _writeClient.cloudPrintDelete(scans: scans, ids: ids),
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<ActionResult> bhpanWrite(BhpanMutation request) async {
    if (request.kind == BhpanMutationKind.upload ||
        request.kind == BhpanMutationKind.uploadFast) {
      final source = request.source;
      if (source == null || source.path.trim().isEmpty) {
        throw const BackendException(UbaaErrorCode.invalidInput);
      }
      final name = bridgeNonBlank(request.name) ?? source.name;
      return bhpanUpload(
        parent: request.target,
        path: source.path,
        name: name,
        transfer: request.transfer,
      );
    }
    try {
      final receipt = await _writeClient.bhpanWrite(
        request: mapBhpanWrite(request),
      );
      return mapBhpanReceiptResult(receipt);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  Future<ActionResult> bhpanUpload({
    required String parent,
    required String path,
    required String name,
    BhpanTransferTask? transfer,
  }) async {
    final existing =
        transfer is LiveBhpanTransferTask &&
            identical(transfer.client, _writeClient)
        ? transfer.control
        : null;
    final owned = existing ?? BridgeBhpanTransfer();
    try {
      final receipt = await _writeClient.bhpanUpload(
        parent: parent,
        path: path,
        name: name,
        transfer: owned,
      );
      return mapBhpanReceiptResult(receipt);
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    } finally {
      if (existing == null) {
        owned.dispose();
      }
    }
  }

  @override
  Future<void> setCourseHubLink({
    required String term,
    required String courseId,
    required bool linked,
  }) async {
    try {
      await _writeClient.setJudgeLink(
        term: term,
        courseId: courseId,
        linked: linked,
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }
}

final class LiveSigninScanHandle implements SigninScanHandle {
  LiveSigninScanHandle(this._client, this._prep);

  final BridgeClient _client;
  final BridgeSigninScanPreparation _prep;

  @override
  Future<ActionResult> commit(String qrContent) async {
    try {
      final (result, route) = await _client.commitSigninScan(
        preparation: _prep,
        qrContent: qrContent,
      );
      return ActionResult(
        operation: WriteOperation.signinCommitScan,
        success: result.success,
        message: result.message,
        resolvedRoute: route,
      );
    } on Object catch (error, stack) {
      throwMappedBridgeError(error, stack);
    }
  }

  @override
  void cancel() => _prep.cancel();
}

Future<ActionResult> executeLiveWrite(
  WriteOperation op,
  Future<BridgeActionResult> Function() run,
) async {
  try {
    final raw = await run();
    return mapBridgeActionResult(op, raw);
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}

YgdkClockinSubmitRequest mapYgdkSubmitRequest(YgdkSubmitInput input) =>
    YgdkClockinSubmitRequest(
      target: YgdkSubmitTarget(
        classifyId: input.action.classifyId,
        itemId: input.action.itemId,
      ),
      startTime: input.startTime,
      endTime: input.endTime,
      place: input.place,
      shareToSquare: input.shareToSquare,
      photo: YgdkPhotoUpload(
        bytes: input.photo.bytes is Uint8List
            ? input.photo.bytes as Uint8List
            : Uint8List.fromList(input.photo.bytes),
        fileName: input.photo.fileName,
        mimeType: input.photo.mimeType,
      ),
    );

BridgeCgyySubmitReservationRequest mapCgyySubmitRequest(
  CgyySubmitInput input,
) => BridgeCgyySubmitReservationRequest(
  venueSiteId: input.actions.first.venueSiteId,
  reservationDate: input.actions.first.reservationDate,
  selections: [
    for (final a in input.actions)
      CgyyReservationSelection(
        spaceId: a.spaceId,
        timeId: a.timeId,
        venueSpaceGroupId: a.venueSpaceGroupId,
      ),
  ],
  phone: input.phone,
  theme: input.theme,
  purposeType: input.purposeType,
  joinerNum: input.joinerNum,
  activityContent: input.activityContent,
  joiners: input.joiners,
  isPhilosophySocialSciences: input.isPhilosophySocialSciences,
  isOffSchoolJoiner: input.isOffSchoolJoiner,
);

BridgeHangzhouCgyyReservationRequest mapHangzhouCgyyRequest(
  HangzhouCgyySubmitInput input,
) => BridgeHangzhouCgyyReservationRequest(
  venueSiteId: input.actions.first.venueSiteId,
  reservationDate: input.actions.first.reservationDate,
  selections: [
    for (final a in input.actions)
      CgyyReservationSelection(
        spaceId: a.spaceId,
        timeId: a.timeId,
        venueSpaceGroupId: a.venueSpaceGroupId,
      ),
  ],
  phone: input.phone,
  challengeId: input.challengeId,
  sliderOffsetX: input.sliderOffsetX,
  tapX: input.tapX,
  tapY: input.tapY,
);

ActionResult mapBhpanReceiptResult(BhpanWriteReceipt receipt) => ActionResult(
  operation: WriteOperation.bhpan,
  success: true,
  message: '操作成功',
  bhpanReceipt: BhpanReceipt(
    item: receipt.item == null ? null : bhpanItem(receipt.item!),
    share: receipt.share,
  ),
);

List<UiError?> mapCloudPrintErrors(List<BridgeError?> raw) => [
  for (final err in raw)
    err == null ? null : UbaaErrorMapper.fromException(bridgeMapError(err)),
];
