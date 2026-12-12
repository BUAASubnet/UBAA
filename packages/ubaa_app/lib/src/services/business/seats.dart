part of '../assistant_business.dart';

extension on BusinessJob {
  Future<String> seat() async {
    final date = criteria.day ?? homeDateKey(homeCampusTime(clock.now()));
    final libraries = await read(LibbookLibrariesKey(date));
    final choices = await paths(
      '选择图书馆',
      presentations<LibbookLibraryPresentation>(
        libraries,
      ).where((p) => p.id.isNotEmpty && p.queryDate == date).toList(),
      (p) => p.name,
    );
    for (final library in choices) {
      final floors = library.storeys.isEmpty
          ? <LibbookStoreyPresentation?>[null]
          : await paths('选择楼层', library.storeys, (p) => p.name);
      for (final floor in floors) {
        final areas = await read(
          LibbookAreasKey(
            premisesId: library.id,
            storeyId: floor?.id,
            day: date,
          ),
        );
        if (areas.resolvedRoute != libraries.resolvedRoute)
          return businessChanged;
        final options = await paths(
          '选择区域',
          presentations<LibbookAreaPresentation>(areas)
              .where(
                (a) =>
                    a.id.isNotEmpty &&
                    (a.premisesId.isEmpty || a.premisesId == library.id) &&
                    (floor == null ||
                        a.storeyId.isEmpty ||
                        a.storeyId == floor.id) &&
                    a.queryDate == date,
              )
              .toList(),
          (a) => businessLabel([a.name, a.areaName]),
        );
        for (final area in options) {
          final label = businessLabel([
            library.name,
            floor?.name,
            area.name,
            area.areaName,
          ]);
          final result = await _area(area.id, label, areas.resolvedRoute!);
          if (result != null) return result;
        }
      }
    }
    return '没有符合条件的可约座位，未提交。';
  }

  Future<String?> _area(String id, String label, ConnectionMode route) async {
    final key = LibbookAreaDetailKey(id);
    final schedule = await read(key);
    if (schedule.resolvedRoute != route) return businessChanged;
    final dates = bookingDays(
      schedule,
      id,
    ).where((d) => criteria.day == null || d.day == criteria.day).toList();
    for (final day in await paths('选择预约日期', dates, (d) => d.day)) {
      final notice = libbookBookingNotice(day, clock.now());
      if (notice != null) {
        if (allowChoice) continue;
        return notice;
      }
      final times = day.timeSlots
          .where(
            (s) =>
                inTime(day: day.day, start: s.start, end: s.end) &&
                s.id.isNotEmpty &&
                s.start.isNotEmpty &&
                s.end.isNotEmpty &&
                day.timeSlots.where((t) => t.id == s.id).length == 1,
          )
          .toList();
      for (final slot in await paths(
        '选择预约时段',
        times,
        (s) => businessLabel([s.start, s.end]),
      )) {
        final seats = LibbookSeatsKey(
          areaId: id,
          day: day.day,
          segment: slot.id,
          startTime: slot.start,
          endTime: slot.end,
        );
        final title = businessLabel([label, day.day, slot.start, slot.end]);
        final rows = await read(seats);
        if (rows.resolvedRoute != route) return businessChanged;
        final options = _seatChoices(rows, seats, title);
        if (allowChoice && !options.any((c) => criteria.matches(c.label)))
          continue;
        var first = true;
        return choose('预约座位', () async {
          if (first) {
            first = false;
            return options;
          }
          final fresh = await read(key);
          final match = bookingDays(
            fresh,
            id,
          ).where((d) => d.day == day.day).singleOrNull;
          if (fresh.resolvedRoute != route ||
              match == null ||
              libbookBookingNotice(match, clock.now()) != null)
            return [];
          final next = match.timeSlots
              .where((s) => s.id == slot.id)
              .singleOrNull;
          if (next == null || next.start != slot.start || next.end != slot.end)
            return [];
          return _seatChoices(await read(seats), seats, title);
        });
      }
    }
    return null;
  }

  List<BusinessChoice> _seatChoices(
    FeatureResult rows,
    LibbookSeatsKey key,
    String label,
  ) {
    final output = <BusinessChoice>[];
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
        BusinessChoice(
          (seat.id, rows.resolvedRoute),
          businessLabel([label, seat.name, seat.number]),
          (_, _) => submit(() => writes.libbookReserve(action)),
          verify: () => records(const LibbookBookingsKey()),
        ),
      );
    }
    return output;
  }
}
