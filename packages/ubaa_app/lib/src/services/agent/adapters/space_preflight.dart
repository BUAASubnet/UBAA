part of 'spaces_adapter.dart';

const _campuses = {'学院路': 1, '沙河': 2, '杭州': 3};
String _libraryCampus(String name) => name.contains('杭州')
    ? '杭州'
    : _campuses.keys.where(name.contains).singleOrNull ?? '北京';

extension _Catalog on _Reader {
  Future<List<_Candidate>> venues(bool hz, BridgeAgentSpace target) async {
    final date = target.start.substring(0, 10);
    final data = await load(CgyySitesKey(hangzhou: hz), target.route);
    final route = data.resolvedRoute!.name;

    final rows = <_Candidate>[];
    for (final site in spaceRecords<CgyySiteRecord>(data)) {
      if (site.id <= 0 ||
          target.site != '${site.id}' ||
          !site.venueName.contains(target.building)) {
        continue;
      }
      final day = await load(
        CgyyDayKey(siteId: site.id, date: date, hangzhou: hz),
        route,
      );
      final info = spaceRecords<CgyyDayRecord>(day).singleOrNull;
      if (info == null ||
          info.venueSiteId != site.id ||
          info.reservationDate != date ||
          info.availableDates.isNotEmpty &&
              !info.availableDates.contains(date) ||
          hz && (info.reservationTotalNum ?? 1) > 1) {
        continue;
      }
      for (final slot in venueSlots(day, site, date)) {
        final start = _stamp(date, slot.start), end = _stamp(date, slot.end);
        if (start == null || end == null) continue;
        final action = slot.action;
        final row = BridgeAgentSpace(
          provider: hz ? 'hangzhou' : 'beijing',
          site: '${site.id}',
          id: '${action.spaceId}',
          segment:
              '${action.timeId}:${action.timeOrdinal}:${action.venueSpaceGroupId}',
          title: businessLabel([site.siteName, slot.facts[TargetField.space]]),
          campus: site.campusName,
          building: site.venueName,
          start: start,
          end: end,
          route: route,
          eligible: true,
          status: '可预约',
        );
        rows.add((row: row, action: action, booking: null));
      }
    }
    return rows;
  }

  Future<List<_Candidate>> seats(BridgeAgentSpace target) async {
    final date = target.start.substring(0, 10);
    final data = await load(LibbookLibrariesKey(date), target.route);
    final route = data.resolvedRoute!.name;
    final rows = <_Candidate>[];
    for (final library in spaceRecords<LibbookLibraryRecord>(data)) {
      if (library.id.isEmpty ||
          library.queryDate != date ||
          library.id != target.site) {
        continue;
      }
      final floors = library.storeys.isEmpty
          ? <LibbookStoreyPresentation?>[null]
          : library.storeys;
      for (final floor in floors) {
        final areas = await load(
          LibbookAreasKey(
            premisesId: library.id,
            storeyId: floor?.id,
            day: date,
          ),
          route,
        );
        for (final area in spaceRecords<LibbookAreaRecord>(areas)) {
          if (area.id.isEmpty ||
              area.queryDate != date ||
              area.id != target.area ||
              area.premisesId.isNotEmpty && area.premisesId != library.id ||
              floor != null &&
                  area.storeyId.isNotEmpty &&
                  area.storeyId != floor.id) {
            continue;
          }
          final building = businessLabel([
            library.name,
            area.areaName.isEmpty ? area.name : area.areaName,
          ]);
          if (!building.contains(target.building)) continue;
          final schedule = await load(LibbookAreaDetailKey(area.id), route);
          final day = bookingDays(
            schedule,
            area.id,
          ).where((item) => item.day == date).singleOrNull;
          if (day == null || libbookBookingNotice(day, clock.now()) != null) {
            continue;
          }
          for (final slot in day.timeSlots) {
            if (slot.id.isEmpty ||
                target.segment != slot.id ||
                day.timeSlots.where((item) => item.id == slot.id).length != 1) {
              continue;
            }
            final start = businessMinute(slot.start),
                end = businessMinute(slot.end);
            if (start == null || end == null || start < 0 || end > 1440) {
              continue;
            }
            final key = LibbookSeatsKey(
              areaId: area.id,
              day: date,
              segment: slot.id,
              startTime: slot.start,
              endTime: slot.end,
            );
            rows.addAll(await _seats(key, library, building, route));
          }
        }
      }
    }
    return rows;
  }

  Future<List<_Candidate>> _seats(
    LibbookSeatsKey key,
    LibbookLibraryRecord library,
    String building,
    String route,
  ) async {
    final data = await load(key, route);
    final rows = <_Candidate>[];
    for (final detail in data.details) {
      final seat = detail.space;
      final action = detail.action<LibbookReserveAction>();
      if (seat is! LibbookSeatRecord ||
          action == null ||
          action.eligibility != ActionEligibility.allowed ||
          seat.id.isEmpty ||
          seat.id != action.seatId) {
        continue;
      }
      final query = (
        key.areaId,
        key.day,
        key.segment,
        key.startTime,
        key.endTime,
      );
      if (query !=
              (
                seat.areaId,
                seat.queryDate,
                seat.segment,
                seat.startTime,
                seat.endTime,
              ) ||
          query !=
              (
                action.areaId,
                action.day,
                action.segment,
                action.startTime,
                action.endTime,
              )) {
        continue;
      }
      final row = BridgeAgentSpace(
        provider: 'seat',
        id: seat.id,
        site: library.id,
        area: key.areaId,
        segment: key.segment,
        title: seat.number,
        building: building,
        campus: _libraryCampus(library.name),
        start: _stamp(key.day, key.startTime)!,
        end: _stamp(key.day, key.endTime)!,
        route: route,
        eligible: true,
        status: '可预约',
      );
      rows.add((row: row, action: action, booking: null));
    }
    return rows;
  }
}
