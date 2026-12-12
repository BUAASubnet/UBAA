part of '../assistant_business.dart';

extension on _Job {
  Future<String> venue(bool hz) async {
    final sites = await read(CgyySitesKey(hangzhou: hz));
    final site = await pick(
      hz ? '选择杭州场馆' : '选择场馆或研讨室',
      presentations<CgyySitePresentation>(
        sites,
      ).where((p) => p.id > 0).toList(),
      (p) => businessLabel([p.campusName, p.venueName, p.siteName]),
    );
    CgyyDayKey key(String date) =>
        CgyyDayKey(siteId: site.id, date: date, hangzhou: hz);
    final initial = await read(
      key(site.queryDate ?? homeDateKey(homeCampusTime(clock.now()))),
    );
    final days = presentations<CgyyDayPresentation>(
      initial,
    ).where((p) => p.venueSiteId == site.id);
    if (days.length != 1) return _changed;
    final dates = days.single.availableDates
        .where((s) => homeParseDate(s) != null)
        .toSet()
        .toList();
    if (dates.isEmpty && homeParseDate(days.single.reservationDate) != null)
      dates.add(days.single.reservationDate);
    final date = await pick('选择预约日期', dates, (date) => date);
    final day = date == days.single.reservationDate
        ? initial
        : await read(key(date));
    final slots = venueSlots(day, site, date);
    final selected = await pick('选择预约时段', slots, (s) => s.label);
    final label = selected.label;
    final action = selected.action;
    if (hz) {
      final form = ui.hangzhou;
      if (form == null) return '当前设备无法进行滑块验证，未提交。';
      final input = await form((
        action: action,
        label: label,
        captcha: () async {
          if (!await current()) throw const AiException(_cancelled);
          return writes.hangzhouCgyyCaptcha();
        },
      ));
      if (input == null || !await current()) return _cancelled;
      return _submitSlot(
        day,
        site,
        key(date),
        selected,
        input.actions,
        () => writes.hangzhouCgyySubmitReservation(input),
      );
    }
    final form = ui.venue;
    if (form == null) return '当前设备无法填写预约表，未提交。';
    final input = await form((
      action: action,
      label: label,
      route: day.resolvedRoute!,
      purposes: (refresh) async {
        if (!await current()) throw const AiException(_cancelled);
        return writes.fetchCgyyPurposes(forceRefresh: refresh);
      },
    ));
    if (input == null || !await current()) return _cancelled;
    return _submitSlot(
      day,
      site,
      key(date),
      selected,
      input.actions,
      () => writes.cgyySubmitReservation(input),
    );
  }

  Future<String> _submitSlot(
    FeatureResult before,
    CgyySitePresentation site,
    CgyyDayKey key,
    BusinessSlot selected,
    List<CgyyReserveAction> actions,
    Future<ActionResult> Function() send,
  ) async {
    final a = selected.action;
    if (actions.length != 1 || !identical(actions.single, a)) return _changed;
    if (!fullAccess &&
        !await ui.confirm(key.hangzhou ? '提交杭州预约' : '提交预约', selected.label))
      return _cancelled;
    final fresh = await read(key);
    final match = venueSlots(fresh, site, key.date).where(
      (s) => s.action.sameReservationTarget(a) && s.action.timeId == a.timeId,
    );
    if (fresh.resolvedRoute != before.resolvedRoute ||
        match.length != 1 ||
        match.single.action.timeOrdinal != a.timeOrdinal ||
        match.single.label != selected.label)
      return _changed;
    return commit(
      () => receipt(send()),
      verify: () => records(CgyyOrdersKey(hangzhou: key.hangzhou)),
    );
  }
}
