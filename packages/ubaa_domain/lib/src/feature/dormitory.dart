import '../common/route.dart';

final class DormitoryInfo {
  const DormitoryInfo({
    required this.campus,
    required this.area,
    required this.building,
    required this.floor,
    required this.room,
    required this.bed,
    required this.bedCode,
  });

  final String campus;
  final String area;
  final String building;
  final String floor;
  final String room;
  final String bed;
  final String bedCode;
}

enum MeterKind { airConditioning, lighting }

final class ElectricityMeter {
  const ElectricityMeter({
    required this.id,
    required this.meterNo,
    required this.kind,
    required this.address,
    required this.remainingKwh,
    required this.unitPriceCents,
    required this.referenceAmountCents,
    required this.readingTime,
  });

  final int id;
  final String meterNo;
  final MeterKind kind;
  final String address;
  final double remainingKwh;
  final int unitPriceCents;
  final int referenceAmountCents;
  final String readingTime;
}

final class DormitorySnapshot {
  const DormitorySnapshot({
    required this.dormitory,
    required this.meters,
    required this.meterNotice,
    required this.route,
  });

  final DormitoryInfo dormitory;
  final List<ElectricityMeter> meters;
  final String? meterNotice;
  final ConnectionMode route;
}

abstract interface class DormitoryService {
  Future<DormitorySnapshot> refresh();
}
