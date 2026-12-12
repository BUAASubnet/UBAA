part of '../assistant_business.dart';

extension on BusinessJob {
  Future<String> venue(bool hz) async {
    final sites = await read(CgyySitesKey(hangzhou: hz));
    final options = await paths(
      hz ? '选择杭州场馆' : '选择场馆或研讨室',
      presentations<CgyySitePresentation>(
        sites,
      ).where((p) => p.id > 0).toList(),
      (p) => businessLabel([p.campusName, p.venueName, p.siteName]),
      facts: siteFacts,
    );
    for (final site in options) {
      final result = await _site(site, hz, sites.resolvedRoute!);
      if (result != null) return result;
    }
    return '没有符合条件的可约场地，未提交。';
  }

  Future<String?> _site(
    CgyySitePresentation site,
    bool hz,
    ConnectionMode route,
  ) async {
    CgyyDayKey key(String date) =>
        CgyyDayKey(siteId: site.id, date: date, hangzhou: hz);
    final initial = await read(
      key(site.queryDate ?? homeDateKey(homeCampusTime(clock.now()))),
    );
    final days = presentations<CgyyDayPresentation>(
      initial,
    ).where((p) => p.venueSiteId == site.id);
    if (days.isEmpty && initial.details.isEmpty) return null;
    if (days.length != 1 || initial.resolvedRoute != route)
      return businessChanged;
    final dates = days.single.availableDates
        .where((s) => homeParseDate(s) != null)
        .toSet()
        .toList();
    if (dates.isEmpty && homeParseDate(days.single.reservationDate) != null)
      dates.add(days.single.reservationDate);
    final options = await paths(
      '选择预约日期',
      dates.where((d) => criteria.day == null || criteria.day == d).toList(),
      (date) => date,
    );
    for (final date in options) {
      final day = date == days.single.reservationDate
          ? initial
          : await read(key(date));
      if (day.resolvedRoute != route) return businessChanged;
      final slots = venueSlots(day, site, date)
          .where(
            (s) =>
                inTime(day: date, start: s.start, end: s.end) &&
                (criteria.matches(s.facts, delegated: allowChoice)),
          )
          .toList();
      if (slots.isEmpty && allowChoice) continue;
      final selected = await pick('选择预约时段', slots, (s) => s.label);
      return _form(day, site, key(date), selected);
    }
    return null;
  }

  Future<String> _form(
    FeatureResult day,
    CgyySitePresentation site,
    CgyyDayKey key,
    BusinessSlot selected,
  ) async {
    final label = selected.label;
    final action = selected.action;
    if (key.hangzhou) {
      final form = ui.hangzhou;
      if (form == null) return '当前设备无法进行滑块验证，未提交。';
      onPhase?.call(AiPhase.interaction);
      final input = await form((
        action: action,
        label: label,
        captcha: () async {
          if (!await current()) throw const AiException(businessCancelled);
          return writes.hangzhouCgyyCaptcha();
        },
      ));
      if (input == null || !await current()) return businessCancelled;
      return _submitSlot(
        day,
        site,
        key,
        selected,
        input.actions,
        () => writes.hangzhouCgyySubmitReservation(input),
      );
    }
    final form = ui.venue;
    if (form == null) return '当前设备无法填写预约表，未提交。';
    onPhase?.call(AiPhase.interaction);
    final input = await form((
      action: action,
      label: label,
      route: day.resolvedRoute!,
      purposes: (refresh) async {
        if (!await current()) throw const AiException(businessCancelled);
        return writes.fetchCgyyPurposes(forceRefresh: refresh);
      },
    ));
    if (input == null || !await current()) return businessCancelled;
    return _submitSlot(
      day,
      site,
      key,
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
    if (actions.length != 1 || !identical(actions.single, a))
      return businessChanged;
    final sites = await read(CgyySitesKey(hangzhou: key.hangzhou));
    final now = presentations<CgyySitePresentation>(
      sites,
    ).where((v) => v.id == site.id).singleOrNull;
    if (sites.resolvedRoute != before.resolvedRoute ||
        now == null ||
        (now.siteName, now.venueName, now.campusName) !=
            (site.siteName, site.venueName, site.campusName))
      return businessChanged;
    final fresh = await read(key);
    final match = venueSlots(fresh, site, key.date).where(
      (s) => s.action.sameReservationTarget(a) && s.action.timeId == a.timeId,
    );
    if (fresh.resolvedRoute != before.resolvedRoute ||
        match.length != 1 ||
        match.single.action.timeOrdinal != a.timeOrdinal ||
        match.single.start != selected.start ||
        match.single.end != selected.end ||
        match.single.label != selected.label ||
        !(criteria.matches(match.single.facts, delegated: allowChoice)))
      return businessChanged;
    return commit(
      () => submit(send),
      verify: () => records(CgyyOrdersKey(hangzhou: key.hangzhou)),
    );
  }
}
