part of '../assistant_business.dart';

extension on BusinessJob {
  Future<String> venue(bool hz) async {
    final sites = await read(CgyySitesKey(hangzhou: hz));
    final path = venuePathFilter;
    if (path != null && sites.resolvedRoute != path.route)
      return businessChanged;
    final options = await paths(
      hz ? '选择杭州场馆' : '选择场馆或研讨室',
      presentations<CgyySitePresentation>(
        sites,
      ).where((p) => p.id > 0 && (path == null || path.site == p.id)).toList(),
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
      dates
          .where(
            (d) =>
                (criteria.day == null || criteria.day == d) &&
                (venuePathFilter?.day == null || venuePathFilter!.day == d),
          )
          .toList(),
      (date) => date,
    );
    for (final date in options) {
      final day = date == days.single.reservationDate
          ? initial
          : await read(key(date));
      if (day.resolvedRoute != route) return businessChanged;
      final slots = venueRanges(this, day, site, key(date));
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
    VenueRange selected,
  ) async {
    final label = selected.label;
    final actions = List<CgyyReserveAction>.unmodifiable(
      selected.slots.map((s) => s.action),
    );
    if (key.hangzhou) {
      final form = ui.hangzhou;
      if (form == null) return '当前设备无法进行滑块验证，未提交。';
      onPhase?.call(AiPhase.interaction);
      final input = await form((
        actions: actions,
        label: label,
        captcha: () async {
          if (!await current()) throw const AiException(businessCancelled);
          return writes.hangzhouCgyyCaptcha();
        },
      ));
      if (input == null) return cancelInput();
      if (!await current()) return businessCancelled;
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
      actions: actions,
      label: label,
      route: day.resolvedRoute!,
      purposes: (refresh) async {
        if (!await current()) throw const AiException(businessCancelled);
        return writes.fetchCgyyPurposes(forceRefresh: refresh);
      },
    ));
    if (input == null) return cancelInput();
    if (!await current()) return businessCancelled;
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
    VenueRange selected,
    List<CgyyReserveAction> actions,
    Future<ActionResult> Function() send,
  ) async {
    if (actions.length != selected.slots.length ||
        actions.indexed.any(
          (e) => !identical(e.$2, selected.slots[e.$1].action),
        )) {
      return businessChanged;
    }
    if (reference != null && !await reference!.recheck(current)) {
      return businessChanged;
    }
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
    final match = venueRanges(
      this,
      fresh,
      now,
      key,
    ).where((range) => sameVenueRange(range, selected));
    if (fresh.resolvedRoute != before.resolvedRoute || match.length != 1)
      return businessChanged;
    return commit(
      () => submit(send),
      verify: () => records(CgyyOrdersKey(hangzhou: key.hangzhou)),
    );
  }
}
