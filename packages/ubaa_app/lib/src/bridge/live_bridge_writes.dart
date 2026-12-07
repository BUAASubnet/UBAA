import 'dart:typed_data';

import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'bhpan/projection.dart';
import 'bridge_adapter.dart';
import 'bridge_exceptions.dart';
import 'live_bridge_mappers.dart';
import 'support/mapping.dart';

final class LiveSigninScanHandle implements SigninScanHandle {
  LiveSigninScanHandle(this._client, this._prep);

  final BridgeClient _client;
  final BridgeSigninScanPreparation _prep;

  @override
  Future<ActionResult> commit(String qrContent) async {
    try {
      final res = await _client.commitSigninScan(
        preparation: _prep,
        qrContent: qrContent,
      );
      return ActionResult(
        operation: WriteOperation.signinCommitScan,
        success: res.success,
        message: res.message,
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

BridgeYgdkSubmitRequest mapYgdkSubmitRequest(YgdkSubmitInput input) =>
    BridgeYgdkSubmitRequest(
      target: BridgeYgdkSubmitTarget(
        classifyId: input.action.classifyId,
        itemId: input.action.itemId,
      ),
      startTime: input.startTime,
      endTime: input.endTime,
      place: input.place,
      shareToSquare: input.shareToSquare,
      photo: BridgePhotoUpload(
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
      BridgeCgyyReservationSelection(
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
      BridgeCgyyReservationSelection(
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

BridgeBhpanWrite mapBhpanWrite(BhpanMutation request) => BridgeBhpanWrite(
  kind: switch (request.kind) {
    BhpanMutationKind.createFolder => BridgeBhpanMutationKind.createFolder,
    BhpanMutationKind.rename => BridgeBhpanMutationKind.rename,
    BhpanMutationKind.move => BridgeBhpanMutationKind.move,
    BhpanMutationKind.copy => BridgeBhpanMutationKind.copy,
    BhpanMutationKind.recycle => BridgeBhpanMutationKind.recycle,
    BhpanMutationKind.restore => BridgeBhpanMutationKind.restore,
    BhpanMutationKind.deleteForever => BridgeBhpanMutationKind.deleteForever,
    BhpanMutationKind.createShare => BridgeBhpanMutationKind.createShare,
    BhpanMutationKind.updateShare => BridgeBhpanMutationKind.updateShare,
    BhpanMutationKind.cancelShare => BridgeBhpanMutationKind.cancelShare,
    BhpanMutationKind.uploadFast || BhpanMutationKind.upload =>
      throw const BackendException(UbaaErrorCode.invalidInput),
  },
  target: request.target,
  name: request.name,
  destination: request.destination,
  settings: request.settings == null
      ? null
      : BridgeBhpanShareSettings(
          title: request.settings!.title,
          expiresAt: request.settings!.expiresAt,
          password: request.settings!.password,
          keepPassword: request.settings!.keepPassword,
          limitedTimes: request.settings!.limitedTimes,
          permissions: [
            for (final p in request.settings!.permissions)
              BridgeBhpanPermission.values[p.index],
          ],
        ),
);

ActionResult mapBhpanReceiptResult(BridgeBhpanReceipt receipt) => ActionResult(
  operation: WriteOperation.bhpan,
  success: true,
  message: '操作成功',
  bhpanReceipt: BhpanReceipt(
    item: receipt.item == null ? null : bhpanItem(receipt.item!),
    share: receipt.share == null ? null : bhpanShare(receipt.share!),
  ),
);

List<UiError?> mapCloudPrintErrors(List<BridgeError?> raw) => [
  for (final err in raw)
    err == null
        ? null
        : UiError(
            code: bridgeTypedErrorCode(err.code),
            title: '云打印操作失败',
            message: err.message,
          ),
];
