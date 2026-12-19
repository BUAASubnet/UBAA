import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../live_bridge_mappers.dart';
import '../support/mapping.dart' show bridgeToConnectionMode;

Future<DormitorySnapshot> bridgeFetchDormitorySnapshot(
  BridgeClient client,
) async {
  try {
    final value = await client.dormitorySnapshot();
    return DormitorySnapshot(
      dormitory: DormitoryInfo(
        campus: value.dormitory.campus,
        area: value.dormitory.area,
        building: value.dormitory.building,
        floor: value.dormitory.floor,
        room: value.dormitory.room,
        bed: value.dormitory.bed,
        bedCode: value.dormitory.bedCode,
      ),
      meters: [
        for (final meter in value.meters)
          ElectricityMeter(
            id: meter.id.toInt(),
            meterNo: meter.meterNo,
            kind: switch (meter.kind) {
              'air_conditioning' => MeterKind.airConditioning,
              'lighting' => MeterKind.lighting,
              _ => throw const FormatException('未知电表类型'),
            },
            address: meter.address,
            remainingKwh: meter.remainingKwh,
            unitPriceCents: meter.unitPriceCents,
            referenceAmountCents: meter.referenceAmountCents.toInt(),
            readingTime: meter.readingTime,
          ),
      ],
      meterNotice: value.meterNotice,
      route: bridgeToConnectionMode(value.route.resolvedRoute),
    );
  } on Object catch (error, stack) {
    throwMappedBridgeError(error, stack);
  }
}
