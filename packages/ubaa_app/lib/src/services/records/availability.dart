import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeAiBusiness, BridgeRecordTopic;
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../store/resource_keys.dart';
import '../../store/resource_store.dart';
import '../assistant_schedule.dart';
import '../assistant_campus.dart';
import '../business/period.dart' show businessMinute, venueSpans;
import '../business/targets.dart';
import 'reader.dart';
import 'intent.dart';

extension RecordAvailability on RecordRead {
  String get _today => homeDateKey(homeCampusTime(store.currentTimestamp()));

  Future<void> libraries() async {
    final date = selection.day ?? _today;
    final data = await feature(LibbookLibrariesKey(date));
    if (data == null) return;
    range = date;
    for (final library in presentations<LibbookLibraryPresentation>(data)) {
      if (library.queryDate != date) {
        partial = true;
        continue;
      }
      if (!library.name.toLowerCase().contains(
        selection.filter.toLowerCase(),
      )) {
        continue;
      }
      if (selection.extra.isEmpty) {
        if (library.id.isNotEmpty && data.resolvedRoute != null)
          action(BridgeAiBusiness.seatReserve, (
            library: library.id,
            floor: null,
            area: null,
            day: date,
            route: data.resolvedRoute!,
          ));
        add(
          library.name,
          '空闲 ${library.freeNum} / ${library.totalNum}',
          location: businessLabel(library.storeys.map((s) => s.name)),
        );
        continue;
      }
      for (final floor
          in library.storeys.isEmpty
              ? <LibbookStoreyPresentation?>[null]
              : library.storeys) {
        if (library.id.isEmpty || floor?.id.isEmpty == true) {
          partial = true;
          continue;
        }
        final areas = await feature(
          LibbookAreasKey(
            premisesId: library.id,
            storeyId: floor?.id,
            day: date,
          ),
        );
        if (areas == null || areas.resolvedRoute != data.resolvedRoute) {
          partial = true;
          continue;
        }
        for (final a in presentations<LibbookAreaPresentation>(areas)) {
          if (a.queryDate != date ||
              a.premisesId.isNotEmpty && a.premisesId != library.id ||
              a.storeyId.isNotEmpty &&
                  floor != null &&
                  a.storeyId != floor.id) {
            continue;
          }
          if (matches([library.name, floor?.name, a.name, a.areaName])) {
            if (a.id.isNotEmpty && data.resolvedRoute != null)
              action(BridgeAiBusiness.seatReserve, (
                library: library.id,
                floor: floor?.id,
                area: a.id,
                day: date,
                route: data.resolvedRoute!,
              ));
            add(
              businessLabel([a.name, a.areaName]),
              '空闲 ${a.freeNum} / ${a.totalNum}',
              location: businessLabel([library.name, floor?.name]),
            );
          }
        }
      }
    }
  }

  Future<void> venues() async {
    final hz = kind == BridgeRecordTopic.hangzhouVenues;
    final op = hz
        ? BridgeAiBusiness.hangzhouReserve
        : BridgeAiBusiness.venueReserve;
    final data = await feature(CgyySitesKey(hangzhou: hz));
    if (data == null) return;
    final day = selection.day;
    final spans = venueSpans(selection.period ?? '');
    bool inWindow(BusinessSlot slot, String date) {
      if (spans == null) {
        return selection.when(date: date, start: slot.start, end: slot.end);
      }
      // 只读清单逐段展示，不把一段的起止时间当作整个查询窗口。
      final start = businessMinute(slot.start), end = businessMinute(slot.end);
      return start != null &&
          end != null &&
          start < end &&
          spans.any((span) => span.from <= start && end <= span.end);
    }

    for (final site in presentations<CgyySitePresentation>(data)) {
      final name = businessLabel([
        site.campusName,
        site.venueName,
        site.siteName,
      ]);
      if (!name.toLowerCase().contains(selection.filter.toLowerCase())) {
        continue;
      }
      if (day == null &&
          selection.period == null &&
          selection.extra.isEmpty &&
          selection.filter.isEmpty) {
        if (site.id > 0 && data.resolvedRoute != null)
          action(op, venuePath(site.id, data.resolvedRoute!));
        add(
          site.siteName,
          businessLabel([site.venueName, site.openStartDate, site.openEndDate]),
          location: site.campusName,
        );
        continue;
      }
      if (site.id <= 0) {
        partial = true;
        continue;
      }
      final date = day ?? site.queryDate ?? _today;
      range = '$date · 仅列学校当前开放的时段';
      final details = await feature(
        CgyyDayKey(siteId: site.id, date: date, hangzhou: hz),
      );
      if (details == null || details.resolvedRoute != data.resolvedRoute) {
        partial = true;
        continue;
      }
      final verified = presentations<CgyyDayPresentation>(details).singleOrNull;
      if (verified?.venueSiteId != site.id ||
          verified?.reservationDate != date) {
        partial = true;
        continue;
      }
      for (final slot in venueSlots(details, site, date)) {
        if (matches([slot.label]) && inWindow(slot, date)) {
          if (data.resolvedRoute != null) {
            action(op, venuePath(site.id, data.resolvedRoute!, slot.action));
          }
          add(site.siteName, slot.label);
        }
      }
    }
  }

  Future<void> availableBoya() async {
    if (store.effectiveGraduate == true) {
      unavailable('博雅课程仅面向本科生。');
      return;
    }
    final fit = kind == BridgeRecordTopic.boyaFit;
    final courses = <int, BykcCoursePresentation>{};
    final allowed = <int>{};
    ConnectionMode? route;
    if (selection.target != null) {
      await _courseInfo();
      return;
    }
    await for (final data in pages(
      (page) => BykcCoursesKey(page: page, all: true),
      all: true,
    )) {
      route = data.resolvedRoute;
      for (final item in data.details) {
        final c = item.presentation;
        if (c is! BykcCoursePresentation ||
            c.status != BykcCourseStatus.available ||
            c.selected == true ||
            bykcDisplayedFull(c)) {
          continue;
        }
        if (!matches([
              c.courseName,
              c.courseTeacher,
              c.categoryDisplayName,
              c.coursePosition,
              ...c.audienceCampuses,
            ]) ||
            !selection.when(start: c.courseStartDate, end: c.courseEndDate)) {
          continue;
        }
        final action = item.action<BykcSelectAction>();
        if (action != null &&
            (action.eligibility != ActionEligibility.allowed ||
                action.courseId != c.id)) {
          continue;
        }
        if (fit && action == null) continue;
        if (courses.containsKey(c.id)) partial = true;
        if (action != null) allowed.add(c.id);
        courses[c.id] = c;
      }
    }
    if (fit && courses.isNotEmpty) await _fit(courses, route);
    int seats(BykcCoursePresentation c) =>
        c.courseMaxCount == null || c.courseCurrentCount == null
        ? -1
        : c.courseMaxCount! - c.courseCurrentCount!;
    final sorted = courses.values.toList()
      ..sort((a, b) => seats(b).compareTo(seats(a)));
    for (final c in sorted) {
      if (c.id > 0) {
        if (allowed.contains(c.id))
          action(BridgeAiBusiness.bykcSelect, (c.id, route, null));
        selection.links[rows.length] = RecordScope(
          kind,
          target: (parent: '', id: '${c.id}', title: c.courseName),
        );
      }
      add(
        c.courseName,
        businessLabel([
          c.categoryDisplayName,
          c.courseTeacher,
          c.courseStartDate,
          c.courseEndDate,
          if (seats(c) >= 0) '余 ${seats(c)} 人',
        ]),
        location: businessLabel([c.coursePosition, ...c.audienceCampuses]),
      );
    }
    note ??= fit ? '已排除与可见日程冲突的课程，按已知余量排序。' : '仅按学校可选状态和已知余量排序，未核对日程。';
  }

  Future<void> _courseInfo() async {
    final target = selection.target!;
    final id = int.parse(target.id);
    final data = await feature(BykcCourseDetailKey(courseId: id, full: true));
    if (data == null) return;
    final c = presentations<BykcCoursePresentation>(data)
        .where((c) => c.id == id && c.courseName == target.title && c.isDetail)
        .singleOrNull;
    if (c == null) {
      unavailable('无法核实对应的课程。');
      return;
    }
    final info = c.supplement;
    add(
      c.courseName,
      businessLabel([
        c.courseTeacher,
        c.courseStartDate,
        c.courseEndDate,
        if (c.courseSelectEndDate != null) '选课截止 ${c.courseSelectEndDate}',
        info?.descriptionPlainText,
        ...?info?.audienceColleges,
        ...?info?.audienceTerms,
        ...?info?.audienceGroups,
      ]),
      location: businessLabel([c.coursePosition, ...c.audienceCampuses]),
    );
  }

  // 目录在线不代表已选课程也已核实；只在本轮许可内补读，之后仍以日程读回为准。
  Future<bool> _refreshFit(
    AgendaQueryResult data,
    ConnectionMode route,
    Future<bool> Function() active,
  ) async {
    bool needs(AgendaFeature feature) => data.sources.any(
      (s) =>
          s.feature == feature &&
          (s.missingScopes.isNotEmpty || s.observations.any(scheduleExpired)),
    );
    final chosen = needs(AgendaFeature.bykc);
    if (chosen) {
      // 槽位在空响应时会保留旧值，必须核实本次只读响应本身。
      final fresh = await client.fetchCoreSlot(
        CoreSlotId.bykcChosen,
        forceRefresh: true,
      );
      if (!await active() ||
          fresh is! FeatureResult ||
          fresh.error != null ||
          fresh.resolvedRoute != route) {
        return false;
      }
      if (fresh.evidence case final info?) {
        evidence(info, CoreSlotId.bykcChosen.staleTime);
        if (!info.complete || info.origin != DataOrigin.online) {
          return false;
        }
      }
    }
    if (needs(AgendaFeature.cgyy)) {
      return AssistantCampus.refreshOrders(store, active, route: route);
    }
    return chosen;
  }

  Future<void> _fit(
    Map<int, BykcCoursePresentation> courses,
    ConnectionMode? route,
  ) async {
    final intervals = <int, BykcCourseInterval>{};
    courses.removeWhere((id, c) {
      final span = BykcCourseInterval.parse(c.courseStartDate, c.courseEndDate);
      if (span == null) {
        partial = true;
        return true;
      }
      if (!span.start.isAfter(store.currentTimestamp())) return true;
      intervals[id] = span;
      return false;
    });
    if (intervals.isEmpty) return;
    final agenda = store.agendaService;
    final term = store.currentAgendaTerm;
    if (agenda == null || term.isEmpty || route == null) {
      unavailable('当前日程不足以核对时间冲突。');
      courses.clear();
      return;
    }
    if (agenda.accountId != owner) throw RecordRevoked();
    final generation = agenda.accountGeneration;
    final start = intervals.values
        .map((i) => i.start)
        .reduce((a, b) => a.isBefore(b) ? a : b);
    final end = intervals.values
        .map((i) => i.end)
        .reduce((a, b) => a.isAfter(b) ? a : b);
    Future<bool> active() async {
      await check();
      if (!identical(store.agendaService, agenda) ||
          agenda.accountId != owner ||
          generation != agenda.accountGeneration ||
          term != store.currentAgendaTerm) {
        throw RecordRevoked();
      }
      return selection.canRefreshCalendar?.call() == true;
    }

    final query = AgendaQuery(
      route: route,
      term: term,
      from: agendaDate(campusDate(start)),
      to: agendaDate(campusDate(end).add(const Duration(days: 1))),
      now: agendaTime(campusDate(store.currentTimestamp())),
      includeHidden: false,
      ygdkEnabled: false,
      ygdkWeekDone: false,
      ygdkTermDone: false,
    );
    await check();
    var data = applicableCalendar(await agenda.query(query), store);
    if (await active() && await _refreshFit(data, route, active)) {
      final updated = await agenda.query(query);
      if (await active()) {
        data = applicableCalendar(updated, store);
      }
    }
    final issue = boyaCalendarIssue(data, store);
    if (issue != null) {
      note = '$issue，仅排除了已知冲突。';
      partial = true;
    }
    courses.removeWhere(
      (id, _) => bykcAgendaConflicts(
        intervals[id]!,
        data.entries,
        courseId: id,
      ).isNotEmpty,
    );
  }
}
