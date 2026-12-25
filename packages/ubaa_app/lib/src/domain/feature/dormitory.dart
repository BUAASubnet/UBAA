import 'package:ubaa_bindings/ubaa_bindings.dart' show DormitorySnapshot;

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show DormitoryInfo, DormitorySnapshot, ElectricityMeter, MeterKind;

/// 读取当前账号的宿舍位置与房间电表读数（只读在线查询）。
typedef ReadDormitory = Future<DormitorySnapshot> Function();
