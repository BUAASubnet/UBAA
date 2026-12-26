import 'package:ubaa_bindings/ubaa_bindings.dart'
    show DormitoryInfo, ElectricityMeter;

import '../common/error.dart';
import '../common/route.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show DormitoryInfo, ElectricityMeter, MeterKind;

/// 当前账号的宿舍位置、电表读数及电表部分的诊断结果。
final class DormitorySnapshot {
  const DormitorySnapshot({
    required this.dormitory,
    required this.meters,
    this.meterNotice,
    this.meterError,
    this.route,
  });

  final DormitoryInfo dormitory;
  final List<ElectricityMeter> meters;
  final String? meterNotice;
  final UiError? meterError;
  final ConnectionMode? route;

  DormitorySnapshot withMeterError(UiError? error) => DormitorySnapshot(
    dormitory: dormitory,
    meters: meters,
    meterNotice: meterNotice,
    meterError: error,
    route: route,
  );
}

/// 读取当前账号的宿舍位置与房间电表读数（只读在线查询）。
typedef ReadDormitory = Future<DormitorySnapshot> Function();
