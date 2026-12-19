part of 'spaces_adapter.dart';

const _campuses = {'学院路': 1, '沙河': 2, '杭州': 3};
String _libraryCampus(String name) => name.contains('杭州')
    ? '杭州'
    : _campuses.keys.where(name.contains).singleOrNull ?? '北京';

extension _Catalog on _Reader {
  Future<List<_Candidate>> search(BridgeSpaceQuery filter) async {
    final rows = <_Candidate>[];
    Future<void> source(
      String name,
      Future<List<_Candidate>> Function() read,
    ) async {
      try {
        rows.addAll(await read());
      } on UiError catch (error) {
        if (requiresAgentAuth(error) || !await valid()) rethrow;
        missing.add(name);
      } on Exception catch (error) {
        if (!canDegradeRead(error) || !await valid()) rethrow;
        missing.add(name);
      }
    }

    switch (filter.scope) {
      case BridgeSpaceScope.freeClassrooms:
        for (final campus in _campuses.entries) {
          if (filter.campuses?.contains(campus.key) ?? true) {
            await source(campus.key, () => classrooms(filter, campus));
          }
        }
      case BridgeSpaceScope.venues:
        if (filter.campuses?.contains('杭州') != true) {
          await source('beijing', () => venues(filter, false, null));
        }
        if (filter.campuses?.contains('杭州') ?? true) {
          await source('hangzhou', () => venues(filter, true, null));
        }
      case BridgeSpaceScope.librarySeats:
        await source('library_seats', () => seats(filter, null));
      case BridgeSpaceScope.myBookings:
        for (final provider in ['beijing', 'hangzhou', 'seat']) {
          await source(provider, () => orders(provider, null));
        }
    }
    return rows;
  }

  Future<List<_Candidate>> classrooms(
    BridgeSpaceQuery filter,
    MapEntry<String, int> campus,
  ) async {
    final date = filter.date!;
    final data = await load(ClassroomsKey(campus: campus.value, date: date));
    for (final room in spaceRecords<ClassroomRecord>(data)) {
      if (room.campus != campus.value ||
          room.queryDate != date ||
          room.name.isEmpty)
        continue;
      rooms.add(
        BridgeRoomAvailability(
          id: room.roomId,
          title: room.name,
          campus: campus.key,
          building: room.floorName,
          sections: room.availableSections,
          route: data.resolvedRoute!.name,
        ),
      );
    }
    return const [];
  }

  Future<List<_Candidate>> venues(
    BridgeSpaceQuery filter,
    bool hz,
    BridgeAgentSpace? target,
  ) async {
    final date = filter.date!;
    final data = await load(CgyySitesKey(hangzhou: hz), target?.route);
    final route = data.resolvedRoute!.name;
    final campus = hz ? null : filter.campuses?.singleOrNull;
    final rows = <_Candidate>[];
    for (final site in spaceRecords<CgyySiteRecord>(data)) {
      if (site.id <= 0 ||
          target != null && target.site != '${site.id}' ||
          campus != null &&
              site.campusName != campus &&
              site.campusName != '${campus}校区' ||
          !site.venueName.contains(filter.building ?? '')) {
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

  Future<List<_Candidate>> seats(
    BridgeSpaceQuery filter,
    BridgeAgentSpace? target,
  ) async {
    final date = filter.date!;
    final data = await load(LibbookLibrariesKey(date), target?.route);
    final route = data.resolvedRoute!.name;
    final rows = <_Candidate>[];
    for (final library in spaceRecords<LibbookLibraryRecord>(data)) {
      if (library.id.isEmpty ||
          library.queryDate != date ||
          target != null && library.id != target.site ||
          filter.campuses?.contains(_libraryCampus(library.name)) == false) {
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
              target != null && area.id != target.area ||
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
          if (!building.contains(filter.building ?? '')) continue;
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
                target != null && target.segment != slot.id ||
                day.timeSlots.where((item) => item.id == slot.id).length != 1) {
              continue;
            }
            final start = businessMinute(slot.start),
                end = businessMinute(slot.end);
            if (start == null ||
                end == null ||
                start < (businessMinute(filter.startTime) ?? 0) ||
                end > (businessMinute(filter.endTime) ?? 1440)) {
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
