import 'package:clock/clock.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../store/resource_keys.dart';
import 'job.dart';
import 'targets.dart';

extension BusinessSeats on BusinessJob {
  Future<String> seat() async {
    if (allowChoice && preferred.isEmpty && await current()) {
      final hints = await seatPreference?.call();
      if (!await current()) return businessCancelled;
      if (hints != null) _applySeatPreference(hints);
    }
    final path = libraryPath;
    final date =
        criteria.day ?? path?.day ?? homeDateKey(homeCampusTime(clock.now()));
    final libraries = await read(LibbookLibrariesKey(date));
    if (path != null &&
        (path.day != date || path.route != libraries.resolvedRoute))
      return businessChanged;
    final choices = await paths(
      '选择图书馆',
      presentations<LibbookLibraryPresentation>(libraries)
          .where(
            (p) =>
                p.id.isNotEmpty &&
                p.queryDate == date &&
                (path == null || p.id == path.library),
          )
          .toList(),
      (p) => p.name,
      facts: (p) => {TargetField.library: p.name},
    );
    for (final library in choices) {
      final floors = library.storeys.isEmpty
          ? <LibbookStoreyPresentation?>[null]
          : await paths(
              '选择楼层',
              library.storeys
                  .where(
                    (floor) => path?.floor == null || floor.id == path!.floor,
                  )
                  .toList(),
              (p) => p.name,
              facts: (p) => {TargetField.floor: p.name},
            );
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
                    (path?.area == null || path!.area == a.id) &&
                    (a.premisesId.isEmpty || a.premisesId == library.id) &&
                    (floor == null ||
                        a.storeyId.isEmpty ||
                        a.storeyId == floor.id) &&
                    a.queryDate == date,
              )
              .toList(),
          (a) => businessLabel([a.name, a.areaName]),
          facts: (a) => {
            TargetField.area: a.areaName.isEmpty ? a.name : a.areaName,
          },
        );
        for (final area in options) {
          final label = businessLabel([
            library.name,
            floor?.name,
            area.name,
            area.areaName,
          ]);
          final result = await _area(
            area.id,
            label,
            areas.resolvedRoute!,
            (library: library.id, floor: floor?.id, day: date),
            {
              TargetField.library: library.name,
              TargetField.floor: floor?.name,
              TargetField.area: area.areaName.isEmpty
                  ? area.name
                  : area.areaName,
            },
          );
          if (result != null) return result;
        }
      }
    }
    return '没有符合条件的可约座位，未提交。';
  }

  void _applySeatPreference(AiSeatPreference hints) {
    seatHints = {
      TargetField.library: hints.library,
      TargetField.floor: hints.floor,
      TargetField.area: hints.area,
      TargetField.name: hints.name,
      TargetField.seat: hints.seat,
    }..removeWhere((_, value) => value == null || value.trim().isEmpty);
  }

  Future<String?> _area(
    String id,
    String label,
    ConnectionMode route,
    ({String library, String? floor, String day}) scope,
    AiBusinessFacts path,
  ) async {
    final key = LibbookAreaDetailKey(id);
    final schedule = await read(key);
    if (schedule.resolvedRoute != route) return businessChanged;
    final dates = bookingDays(schedule, id)
        .where(
          (d) =>
              (criteria.day == null || d.day == criteria.day) &&
              (libraryPath == null || libraryPath!.day == d.day),
        )
        .toList();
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
        final options = _seatChoices(rows, seats, title, path);
        if (allowChoice &&
            !options.any(
              (c) => criteria.matches(c.facts, delegated: allowChoice),
            ))
          continue;
        var first = true;
        return choose('预约座位', () async {
          if (first) {
            first = false;
            return options;
          }
          if (!await _sameArea(scope, path, id, route)) return [];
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
          return _seatChoices(await read(seats), seats, title, path);
        });
      }
    }
    return null;
  }

  Future<bool> _sameArea(
    ({String library, String? floor, String day}) scope,
    AiBusinessFacts path,
    String areaId,
    ConnectionMode route,
  ) async {
    final libraries = await read(LibbookLibrariesKey(scope.day));
    final library = presentations<LibbookLibraryPresentation>(
      libraries,
    ).where((l) => l.id == scope.library).singleOrNull;
    if (libraries.resolvedRoute != route ||
        library == null ||
        library.queryDate != scope.day ||
        library.name != path[TargetField.library])
      return false;
    if (scope.floor != null &&
        library.storeys.where((f) => f.id == scope.floor).singleOrNull?.name !=
            path[TargetField.floor])
      return false;
    final areas = await read(
      LibbookAreasKey(
        premisesId: scope.library,
        storeyId: scope.floor,
        day: scope.day,
      ),
    );
    final area = presentations<LibbookAreaPresentation>(
      areas,
    ).where((a) => a.id == areaId).singleOrNull;
    return areas.resolvedRoute == route &&
        area != null &&
        area.queryDate == scope.day &&
        (area.premisesId.isEmpty || area.premisesId == scope.library) &&
        (scope.floor == null ||
            area.storeyId.isEmpty ||
            area.storeyId == scope.floor) &&
        (area.areaName.isEmpty ? area.name : area.areaName) ==
            path[TargetField.area];
  }

  List<BusinessChoice> _seatChoices(
    FeatureResult rows,
    LibbookSeatsKey key,
    String label,
    AiBusinessFacts path,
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
          facts: {
            ...path,
            TargetField.name: seat.name,
            TargetField.seat: seat.number,
            TargetField.number: seat.number,
          },
          verify: () => records(const LibbookBookingsKey()),
        ),
      );
    }
    return output;
  }
}
