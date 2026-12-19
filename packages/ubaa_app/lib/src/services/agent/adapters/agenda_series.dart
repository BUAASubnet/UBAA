import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../bridge/agenda/models.dart';

typedef SeriesPreview =
    Future<BridgeAgendaPreview> Function({
      BridgeAgendaItem? previous,
      required BridgeAgendaDraft draft,
      required BridgeAgendaEditScope scope,
      BridgeAgendaTime? at,
    });

String? agendaStamp(AgendaTime? time) =>
    agendaValue(time)?.toIso8601String().substring(0, 19);
AgendaTime agentTime(String stamp) =>
    AgendaTime(rfc3339: '$stamp+08:00', timezone: 'Asia/Shanghai');

extension AgentSeries on BridgeAgentAgenda {
  AgendaEditScope get editScope => switch (scope) {
    'this' => AgendaEditScope.thisOccurrence,
    'this_and_future' => AgendaEditScope.thisAndFuture,
    'all' || null => AgendaEditScope.all,
    _ => throw const FormatException('未知日程范围'),
  };
  AgendaTime? get at =>
      occurrenceStart == null ? null : agentTime(occurrenceStart!);
  String get rangeLabel => switch (scope) {
    'this' => '仅本次',
    'this_and_future' => '本次及以后',
    'all' => '整个系列',
    _ => '',
  };

  bool replaces(AgendaOccurrence? entry) {
    if (entry == null || id != entry.itemId) return false;
    if (editScope == AgendaEditScope.all) return true;
    final order = entry.recurrenceId.compareTo(at!.rfc3339);
    return order == 0 ||
        (editScope == AgendaEditScope.thisAndFuture && order > 0);
  }

  AgendaContent? before(AgendaItem row) {
    if (row.deletedAt != null || row.id != id) return null;
    if (row.rrule == null) {
      return scope == null && at == null ? row.content : null;
    }
    final original = at;
    if (original == null ||
        row.exdates.any((day) => day.rfc3339 == original.rfc3339)) {
      return null;
    }
    if (scope == 'all') return row.content;
    if (scope == null && action != BridgeAgentAgendaAction.setCompletion) {
      return null;
    }
    for (final entry in row.overrides) {
      if (entry.recurrenceId == original.rfc3339) return entry.content;
    }
    final base = row.content;
    final length = agendaValue(base.end)?.difference(agendaValue(base.start)!);
    return AgendaContent(
      kind: base.kind,
      title: base.title,
      allDay: base.allDay,
      due: length == null ? original : null,
      start: length == null ? null : original,
      end: length == null
          ? null
          : agentTime(
              agendaValue(
                original,
              )!.add(length).toIso8601String().substring(0, 19),
            ),
      location: base.location,
      notes: base.notes,
      color: base.color,
      courseKey: base.courseKey,
      courseName: base.courseName,
    );
  }

  Future<BridgeAgendaPreview?> expand(
    SeriesPreview preview,
    AgendaItem? row,
    AgendaContent content,
  ) async {
    if (rrule == null ||
        scope == 'this' ||
        action == BridgeAgentAgendaAction.delete ||
        action == BridgeAgentAgendaAction.setCompletion) {
      return null;
    }
    return preview(
      previous: row == null ? null : toAgendaItem(row),
      draft: BridgeAgendaDraft(
        content: toAgendaContent(content),
        rrule: rrule,
        exdates: const [],
      ),
      scope: toAgendaEditScope(editScope),
      at: at == null ? null : toAgendaTime(at!),
    );
  }

  bool deleted(AgendaItem? row) {
    if (row == null || row.deletedAt != null) return scope != 'this';
    return switch (editScope) {
      AgendaEditScope.all => false,
      AgendaEditScope.thisOccurrence => row.exdates.any(
        (day) => day.rfc3339 == at!.rfc3339,
      ),
      AgendaEditScope.thisAndFuture =>
        row.rrule?.split(';').contains('UNTIL=${_until(at!)}') == true,
    };
  }
}

String _until(AgendaTime time) => DateTime.parse(time.rfc3339)
    .subtract(const Duration(seconds: 1))
    .toIso8601String()
    .replaceAll(RegExp('[-:]'), '')
    .replaceFirst('.000Z', 'Z');

void reviewBatchSeries(
  List<BridgeAgentPrepared> batch,
  List<List<BridgeAgendaFact>> spans,
) {
  for (final (index, targets) in spans.indexed) {
    for (final (other, peers) in spans.indexed) {
      if (index == other || (targets.length <= 1 && peers.length <= 1)) {
        continue;
      }
      for (final peer in peers) {
        if (peer.end == null) continue;
        final conflict = targets.any(
          (target) =>
              target.end != null &&
              (target.start != batch[index].agenda.start ||
                  peer.start != batch[other].agenda.start) &&
              target.start.compareTo(peer.end!) < 0 &&
              peer.start.compareTo(target.end!) < 0,
        );
        if (conflict) {
          batch[index].confirmation.conflicts.add(
            '同批日程：${peer.title} ${peer.start} 至 ${peer.end}',
          );
        }
      }
    }
  }
}

BridgeAgendaFact? agendaFact(AgendaEntry entry) {
  final feature = entry.school?.navigation.feature;
  if (feature != null &&
      feature != AgendaFeature.schedule &&
      feature != AgendaFeature.exam &&
      feature != AgendaFeature.cgyy) {
    return null;
  }
  final local = entry.local;
  final start = agendaStart(entry) ?? agendaValue(entry.timing.due);
  if (start == null) return null;
  return BridgeAgendaFact(
    id: local?.itemId,
    title: local?.content.title ?? entry.school?.title ?? '已有事项',
    start: start.toIso8601String().substring(0, 19),
    end: agendaEnd(entry)?.toIso8601String().substring(0, 19),
    inactive: entry.hidden || entry.completed,
  );
}
