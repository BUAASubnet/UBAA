import 'package:ubaa_app/src/services/assistant_types.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../store/resource_store.dart';
import '../../assistant_schedule.dart';
import 'agenda_adapter.dart';
import 'assignments_adapter.dart';

BridgeAgentCampus agentCampus(ResourceStore? store) =>
    switch (store?.accountScopeSnapshot.effectiveCampus) {
      null => BridgeAgentCampus.unknown,
      CampusArea.beijing => BridgeAgentCampus.beijing,
      CampusArea.hangzhou => BridgeAgentCampus.hangzhou,
    };

BridgeTimelineSource? timelineSource(AgendaEntry entry) =>
    switch (entry.school?.navigation.feature) {
      AgendaFeature.schedule => BridgeTimelineSource.courses,
      AgendaFeature.exam => BridgeTimelineSource.exams,
      AgendaFeature.cgyy => BridgeTimelineSource.bookings,
      null => entry.local == null ? null : BridgeTimelineSource.agenda,
      AgendaFeature.bykc ||
      AgendaFeature.spoc ||
      AgendaFeature.judge ||
      AgendaFeature.signin ||
      AgendaFeature.ygdk => null,
    };
String? _stamp(DateTime? value) => value?.toIso8601String().substring(0, 19);

final class AgentScheduleAdapter {
  AgentScheduleAdapter(this.assignments, this.agenda);
  final AgentAssignmentsAdapter assignments;
  final AgentAgendaAdapter agenda;
  Future<BridgeAgentReply> read(
    BridgeAgentRead request,
    Future<bool> Function() valid,
  ) async {
    switch (request.kind) {
      case BridgeAgentReadKind.assignments:
        return assignments.assignments();
      case BridgeAgentReadKind.assignmentDetail:
        return assignments.detail(request);
      case BridgeAgentReadKind.timeline:
        return timeline(request.timeline!, valid);
      case BridgeAgentReadKind.memories:
        throw const FormatException('记忆请求不属于时间轴');
    }
  }

  Future<BridgeAgentReply> timeline(
    BridgeTimelineQuery query,
    Future<bool> Function() valid,
  ) async {
    final store = assignments.store;
    final sources = query.sources.toSet();
    if (agentCampus(store) != BridgeAgentCampus.beijing) {
      sources.remove(BridgeTimelineSource.bookings);
    }
    final localOnly = sources.every(
      (source) => source == BridgeTimelineSource.agenda,
    );
    final data = await loadSchedule(
      agenda.service,
      localOnly ? null : store,
      scope: (
        route: localOnly ? null : agenda.route,
        term: '',
        includeHidden: query.hiddenOnly == true,
      ),
      range: (
        from: query.startDate,
        to: agendaDate(
          DateTime.parse(
            '${query.endDate}T00:00:00Z',
          ).add(const Duration(days: 1)),
        ),
      ),
      refresh: agentCalendarRefresh(localOnly ? null : store),
      sources: {
        if (sources.contains(BridgeTimelineSource.courses))
          BridgeAiSource.schedule,
        if (sources.contains(BridgeTimelineSource.exams)) BridgeAiSource.exam,
        if (sources.contains(BridgeTimelineSource.bookings))
          BridgeAiSource.cgyy,
      },
      valid: valid,
    );
    final missing = <BridgeTimelineSource>{};
    final issues = missingCalendar(data, store);
    var stale = false;
    for (final (source, feature, origin) in const [
      (
        BridgeTimelineSource.courses,
        AgendaFeature.schedule,
        BridgeAiSource.schedule,
      ),
      (BridgeTimelineSource.exams, AgendaFeature.exam, BridgeAiSource.exam),
      (BridgeTimelineSource.bookings, AgendaFeature.cgyy, BridgeAiSource.cgyy),
    ]) {
      if (!sources.contains(source)) continue;
      if (data.schoolCacheFailure != null || issues.contains(origin)) {
        missing.add(source);
      }
      stale |= data.sources
          .where((row) => row.feature == feature)
          .expand((row) => row.observations)
          .any(scheduleExpired);
    }
    final items = _entries(data, sources, missing, query.hiddenOnly == true);
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.read,
      timeline: BridgeTimeline(
        items: items,
        missingSources: missing.toList(),
        stale: stale,
      ),
    );
  }

  List<BridgeTimelineEntry> _entries(
    AgendaQueryResult data,
    Set<BridgeTimelineSource> sources,
    Set<BridgeTimelineSource> missing,
    bool hiddenOnly,
  ) {
    final items = <BridgeTimelineEntry>[];
    for (final entry in data.entries) {
      final source = timelineSource(entry);
      if (source == null || !sources.contains(source)) continue;
      if (entry.hidden != hiddenOnly) continue;
      final start = agendaStart(entry),
          end = agendaEnd(entry),
          due = agendaValue(entry.timing.due);
      if (due == null &&
          (start == null || end == null || !start.isBefore(end))) {
        if (entry.timing.kind != AgendaTimingKind.undated) missing.add(source);
        continue;
      }
      final local = entry.local, school = entry.school;
      final rule = local?.rrule;
      items.add(
        BridgeTimelineEntry(
          rrule: rule,
          occurrenceStart: rule == null
              ? null
              : _stamp(campusDate(DateTime.parse(local!.recurrenceId))),
          allDay: local?.content.allDay,
          schoolSource: school?.key.source,
          id: local?.itemId ?? school!.key.upstreamId,
          source: source,
          title: local?.content.title ?? school!.title,
          location: local?.content.location ?? school?.location,
          start: _stamp(start),
          end: _stamp(end),
          due: _stamp(due),
          status: entry.hidden
              ? 'hidden'
              : entry.completed
              ? 'completed'
              : due == null
              ? 'scheduled'
              : 'pending',
        ),
      );
    }
    return items;
  }
}
