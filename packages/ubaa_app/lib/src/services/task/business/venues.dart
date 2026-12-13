part of '../../task_business.dart';

typedef _Venue = ({
  BridgeTaskVenue row,
  List<CgyyReserveAction> actions,
  ConnectionMode route,
});

extension on TaskBusiness {
  Future<BridgeTaskReadResult> _readVenues(
    BridgeTaskRead request,
    BusinessCurrent current,
    List<_Venue> options,
  ) async {
    final campus = request.campus?.replaceFirst(RegExp(r'校区$'), '');
    if (!AssistantCampus.includesCgyy(resources) ||
        tools?.campus == AiCampus.hangzhou ||
        campus != null && campus != '沙河' && campus != '学院路') {
      return _unavailable(request, unsupported: true);
    }
    final date = request.date;
    if (date == null || homeParseDate(date) == null) {
      return _unavailable(request);
    }
    final client = _client;
    final sites = await client.fetchDynamicSlot(
      const CgyySitesKey(),
      forceRefresh: true,
    );
    if (sites is! FeatureResult ||
        sites.resolvedRoute == null ||
        sites.evidence?.origin != DataOrigin.online) {
      return _unavailable(request);
    }
    final route = sites.resolvedRoute!;
    final rows = <BridgeTaskVenue>[];
    var complete = sites.evidence!.complete;
    final ids = <int>{};
    for (final site in presentations<CgyySitePresentation>(sites)) {
      if (campus != null && !site.campusName.contains(campus)) continue;
      if (site.id <= 0 || !ids.add(site.id)) {
        complete = false;
        continue;
      }
      if (!await current()) throw const AiException('任务已停止');
      final Object? day;
      try {
        day = await client.fetchDynamicSlot(
          CgyyDayKey(siteId: site.id, date: date),
          forceRefresh: true,
        );
      } on BackendException catch (e) {
        if (_authentication(e) || e.accountMismatch || e.clientDisposed) {
          rethrow;
        }
        complete = false;
        continue;
      }
      if (day is! FeatureResult ||
          day.resolvedRoute != route ||
          day.error != null) {
        complete = false;
        continue;
      }
      if (!_appendSite(day, site, date, route, rows, options)) complete = false;
    }
    return BridgeTaskReadResult(
      id: request.id,
      venues: rows,
      coverage: complete
          ? BridgeTaskCoverage.complete
          : BridgeTaskCoverage.partial,
      resolvedRoute: toConnectionMode(route),
      fetchedAtMs: sites.evidence!.fetchedAt.millisecondsSinceEpoch,
    );
  }
}

bool _appendSite(
  FeatureResult day,
  CgyySitePresentation site,
  String date,
  ConnectionMode route,
  List<BridgeTaskVenue> rows,
  List<_Venue> options,
) {
  final info = presentations<CgyyDayPresentation>(day).singleOrNull;
  if (info == null ||
      info.venueSiteId != site.id ||
      info.reservationDate != date ||
      info.availableDates.isNotEmpty && !info.availableDates.contains(date)) {
    return false;
  }
  var complete = true;
  final slots = venueSlots(day, site, date);
  final eligible = day.details.where(
    (d) => d.action<CgyyReserveAction>() != null,
  );
  if (eligible.length != slots.length) complete = false;
  // 占用说明正文留在原页面。组合时段只要有一段受限就不能预约。
  final restricted = <CgyyReserveAction>{
    for (final detail in eligible)
      if (detail.presentation case CgyySlotPresentation(adminRemark: != null))
        detail.action<CgyyReserveAction>()!,
  };
  final seen = <BridgeCgyyReservationTarget>{};
  for (final slot in slots) {
    final from = _minute(slot.start, date), to = _minute(slot.end, date);
    if (from == null ||
        to == null ||
        from >= to ||
        !seen.add(_target(slot.action))) {
      complete = false;
      continue;
    }
    void add(List<BusinessSlot> selected, int end) {
      final actions = List<CgyyReserveAction>.unmodifiable(
        selected.map((s) => s.action),
      );
      final row = BridgeTaskVenue(
        levels:
            [
                  site.campusName,
                  site.venueName,
                  site.siteName,
                  slot.facts[TargetField.space],
                ]
                .whereType<String>()
                .map((s) => s.trim())
                .where((s) => s.isNotEmpty)
                .toList(),
        start: _slotTime(date, from),
        end: _slotTime(date, end),
        available: true,
        restriction: actions.any(restricted.contains) ? '受限' : null,
        targets: actions.map(_target).toList(),
      );
      rows.add(row);
      if (row.restriction == null) {
        options.add((row: row, actions: actions, route: route));
      }
    }

    add([slot], to);
    // 北京最多连续两段，既要序号相邻，也要实际时刻首尾相接。
    final next = slots
        .where(
          (s) =>
              s.action.timeOrdinal == slot.action.timeOrdinal + 1 &&
              s.action.timeId != slot.action.timeId &&
              s.action.canAppendTo([slot.action], hangzhou: false) &&
              _minute(s.start, date) == to,
        )
        .singleOrNull;
    final end = _minute(next?.end, date);
    if (next != null && end != null && end > to) add([slot, next], end);
  }
  return complete;
}

int? _minute(String? text, String date) {
  if (text == null || text.contains('-') && businessDate(text) != date) {
    return null;
  }
  return businessMinute(text);
}

BridgeAgendaTime _slotTime(String day, int minute) => toAgendaTime(
  agendaTime(DateTime.parse('${day}T00:00:00Z').add(Duration(minutes: minute))),
);

BridgeCgyyReservationTarget _target(CgyyReserveAction a) =>
    BridgeCgyyReservationTarget(
      venueSiteId: a.venueSiteId,
      reservationDate: a.reservationDate,
      spaceId: a.spaceId,
      timeId: a.timeId,
      timeOrdinal: a.timeOrdinal,
      venueSpaceGroupId: a.venueSpaceGroupId,
    );
