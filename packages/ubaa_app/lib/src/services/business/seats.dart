part of '../assistant_business.dart';

extension on _Job {
  Future<String> seat() async {
    final today = homeDateKey(homeCampusTime(clock.now()));
    final libraries = await read(LibbookLibrariesKey(today));
    final library = await pick(
      '选择图书馆',
      presentations<LibbookLibraryPresentation>(
        libraries,
      ).where((p) => p.id.isNotEmpty && p.queryDate == today).toList(),
      (p) => p.name,
    );
    final floor = library.storeys.isEmpty
        ? null
        : await pick('选择楼层', library.storeys, (p) => p.name);
    final areas = await read(
      LibbookAreasKey(premisesId: library.id, storeyId: floor?.id, day: today),
    );
    final area = await pick(
      '选择区域',
      presentations<LibbookAreaPresentation>(areas)
          .where(
            (a) =>
                a.id.isNotEmpty &&
                (a.premisesId.isEmpty || a.premisesId == library.id) &&
                (floor == null ||
                    a.storeyId.isEmpty ||
                    a.storeyId == floor.id) &&
                a.queryDate == today,
          )
          .toList(),
      (a) => businessLabel([a.name, a.areaName]),
    );
    final key = LibbookAreaDetailKey(area.id);
    final schedule = await read(key);
    final days = bookingDays(schedule, area.id);
    final day = await pick('选择预约日期', days, (d) => d.day);
    final notice = libbookBookingNotice(day, clock.now());
    if (notice != null) return notice;
    final slot = await pick(
      '选择预约时段',
      day.timeSlots
          .where(
            (s) =>
                s.id.isNotEmpty &&
                s.start.isNotEmpty &&
                s.end.isNotEmpty &&
                day.timeSlots.where((t) => t.id == s.id).length == 1,
          )
          .toList(),
      (s) => businessLabel([s.start, s.end]),
    );
    final seats = LibbookSeatsKey(
      areaId: area.id,
      day: day.day,
      segment: slot.id,
      startTime: slot.start,
      endTime: slot.end,
    );
    final label = businessLabel([
      library.name,
      floor?.name,
      area.areaName,
      day.day,
      slot.start,
      slot.end,
    ]);
    Future<List<_Choice>> load() async {
      final latest = await read(key);
      final match = bookingDays(latest, area.id).where((d) => d.day == day.day);
      if (latest.resolvedRoute != schedule.resolvedRoute ||
          match.length != 1 ||
          libbookBookingNotice(match.single, clock.now()) != null)
        return [];
      final slots = match.single.timeSlots.where((s) => s.id == slot.id);
      if (slots.length != 1 ||
          slots.single.start != slot.start ||
          slots.single.end != slot.end)
        return [];
      final rows = await read(seats);
      return _seatChoices(rows, seats, label);
    }

    return choose('预约座位', load);
  }

  List<_Choice> _seatChoices(
    FeatureResult rows,
    LibbookSeatsKey key,
    String label,
  ) {
    final output = <_Choice>[];
    for (final row in rows.details) {
      final seat = row.presentation;
      final action = row.action<LibbookReserveAction>();
      if (seat is! LibbookSeatPresentation ||
          action == null ||
          action.eligibility != ActionEligibility.allowed ||
          seat.id.isEmpty ||
          seat.id != action.seatId)
        continue;
      final query = (
        key.areaId,
        key.day,
        key.segment,
        key.startTime,
        key.endTime,
      );
      if (query !=
              (
                action.areaId,
                action.day,
                action.segment,
                action.startTime,
                action.endTime,
              ) ||
          query !=
              (
                seat.areaId,
                seat.queryDate,
                seat.segment,
                seat.startTime,
                seat.endTime,
              ))
        continue;
      output.add(
        _Choice(
          (seat.id, rows.resolvedRoute),
          businessLabel([label, seat.name, seat.number]),
          (_, _) => receipt(writes.libbookReserve(action)),
          verify: () => records(const LibbookBookingsKey()),
        ),
      );
    }
    return output;
  }
}
