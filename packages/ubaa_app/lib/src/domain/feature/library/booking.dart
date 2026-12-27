import 'package:ubaa_bindings/ubaa_bindings.dart'
    show ActionEligibility, LibBookBooking, LibBookDaySchedule, LibBookSeat;

import '../../write/actions.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        LibBookArea,
        LibBookAreaSchedule,
        LibBookBooking,
        LibBookBookingsPage,
        LibBookDaySchedule,
        LibBookLibrary,
        LibBookSeat,
        LibBookStorey,
        LibBookTimeSlot;

final _hhMmPattern = RegExp(r'^\d{2}:\d{2}$');

/// 预约页和助手使用同一北京时间窗口。窗口外不读取座位。
String? libbookBookingNotice(LibBookDaySchedule day, DateTime now) {
  int? minutes(String? value) {
    if (value == null || !_hhMmPattern.hasMatch(value)) return null;
    final parts = value.split(':').map(int.parse).toList();
    return parts[0] < 24 && parts[1] < 60 ? parts[0] * 60 + parts[1] : null;
  }

  final start = minutes(day.bookStart);
  final end = minutes(day.bookEnd);
  final close = minutes(day.bookClose);
  if (start == null ||
      end == null ||
      close == null ||
      start > end ||
      start > close) {
    return '预约开放时间暂不可用，请刷新后重试';
  }
  final shanghai = now.toUtc().add(const Duration(hours: 8));
  final current = shanghai.hour * 60 + shanghai.minute;
  if (current < start || current > end || current > close) {
    return '预约开放时间：${day.bookStart}–${end < close ? day.bookEnd : day.bookClose}（北京时间）';
  }
  return null;
}

extension LibBookSeatWriteX on LibBookSeat {
  /// 按本次读取的精确作用域（分区/日期/时段/起止时刻）与写入资格派生预约能力。
  LibbookReserveAction? reserveAction({
    required String areaId,
    required String day,
    required String segment,
    required String startTime,
    required String endTime,
    required bool writesEnabled,
  }) {
    final target = reserveTarget?.trim();
    if (target == null || target.isEmpty) return null;
    if (<String>[
      areaId,
      day,
      segment,
      startTime,
      endTime,
    ].any((value) => value.trim().isEmpty)) {
      return null;
    }
    return LibbookReserveAction(
      areaId: areaId.trim(),
      seatId: target,
      day: day.trim(),
      segment: segment.trim(),
      startTime: startTime.trim(),
      endTime: endTime.trim(),
      eligibility: writesEnabled
          ? reserveEligibility
          : ActionEligibility.unknown,
    );
  }
}

extension LibBookBookingWriteX on LibBookBooking {
  /// 按当前预约分页上下文与写入资格派生取消能力。
  LibbookCancelAction? cancelAction({
    required int page,
    required int limit,
    required bool writesEnabled,
  }) {
    final target = cancelTarget?.trim();
    if (target == null || target.isEmpty || page <= 0 || limit <= 0) {
      return null;
    }
    return LibbookCancelAction(
      bookingId: target,
      page: page,
      limit: limit,
      eligibility: writesEnabled
          ? cancelEligibility
          : ActionEligibility.unknown,
    );
  }
}
