import 'package:ubaa_bindings/ubaa_bindings.dart' show DormitorySnapshot;

import '../store/read_result.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show DormitoryInfo, DormitorySnapshot, ElectricityMeter, MeterKind;

/// 读取当前账号的宿舍位置与房间电表读数（只读在线查询）。
typedef ReadDormitory = Future<ReadResult<DormitorySnapshot>> Function();
