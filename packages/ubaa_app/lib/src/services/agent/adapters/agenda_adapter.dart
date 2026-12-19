import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../store/resource_store.dart';
import '../../assistant_schedule.dart';
import '../../../bridge/agenda/models.dart';
import 'agenda_overlay.dart';
import 'agenda_series.dart';
import '../host_resources.dart';

typedef _Prepared = ({
  BridgeAgentAgenda agenda,
  AgendaContent content,
  AgendaContent? previous,
  Object? version,
  String? expectedRule,
  List<BridgeAgendaFact> targets,
  List<String> conflicts,
  List<BridgeAgendaFact>? created,
});

final class AgentAgendaAdapter {
  AgentAgendaAdapter(
    this.service, {
    this.store,
    this.changed,
    this.route,
    this.review = reviewAgentAgenda,
    this.preview = previewAgentSeries,
  });
  final BridgeAgendaReview Function({
    required BridgeAgendaFact target,
    required List<BridgeAgendaFact> rows,
    required List<BridgeAgendaFact> created,
  })
  review;
  final SeriesPreview preview;
  final AgendaService service;
  final ResourceStore? store;
  final void Function()? changed;
  final ConnectionMode? route;

  Future<List<String>?> _conflicts(
    BridgeAgentAgenda agenda,
    List<BridgeAgendaFact> targets,
    List<BridgeAgendaFact>? created,
    Future<bool> Function() valid,
  ) async {
    if (agenda.action == BridgeAgentAgendaAction.delete ||
        agenda.action == BridgeAgentAgendaAction.setCompletion) {
      return [];
    }
    if (targets.isEmpty) return ['没有可核实的发生项'];
    final start = DateTime.parse('${targets.first.start}Z');
    final end = targets
        .map(
          (target) => target.end == null
              ? DateTime.parse(
                  '${target.start}Z',
                ).add(const Duration(seconds: 1))
              : DateTime.parse('${target.end}Z'),
        )
        .reduce((left, right) => left.isAfter(right) ? left : right);
    final result = await assistantSchedule(
      service,
      store,
      scope: (route: route, term: store?.currentAgendaTerm ?? ''),
      from: agendaDate(start),
      to: agendaDate(
        end
            .subtract(const Duration(microseconds: 1))
            .add(const Duration(days: 1)),
      ),
      refresh: agentCalendarRefresh(store),
      valid: valid,
    );
    final rows = [
      for (final entry in result.entries)
        if (!agenda.replaces(entry.local)) ?agendaFact(entry),
    ];
    final conflicts = <String>{};
    String? previousEnd;
    for (final target in targets) {
      if (previousEnd != null && previousEnd.compareTo(target.start) > 0) {
        conflicts.add('系列内时段重叠：${target.start}');
      }
      previousEnd = target.end;
      final checked = review(
        target: target,
        rows: rows,
        created: created ?? const [],
      );
      if (agenda.action == BridgeAgentAgendaAction.create &&
          checked.matches.isNotEmpty) {
        return null;
      }
      conflicts.addAll(checked.conflicts);
    }
    return [
      ...conflicts,
      if (result.schoolCacheFailure != null ||
          missingCalendar(result, store).isNotEmpty)
        '部分学校日程未核实',
    ];
  }

  Future<_Prepared?> _resolve(
    BridgeAgentAgenda request,
    Future<bool> Function() valid, [
    List<BridgeAgendaFact>? created,
  ]) async {
    final id = request.id;
    final original = id == null ? null : await service.get(id);
    final before = original == null ? null : request.before(original);
    if (request.action != BridgeAgentAgendaAction.create && before == null) {
      return null;
    }
    final allDay = request.allDay ?? before?.allDay ?? false;
    final title = request.title ?? before?.title;
    final start = request.start ?? agendaStamp(before?.start ?? before?.due);
    final end = request.end ?? agendaStamp(before?.end);
    if (start == null ||
        (allDay &&
            (!start.endsWith('T00:00:00') ||
                end == null ||
                !end.endsWith('T00:00:00'))) ||
        title == null ||
        title.trim().isEmpty ||
        (end != null && start.compareTo(end) >= 0)) {
      return null;
    }
    if (before != null && (before.kind == AgendaKind.task) != (end == null)) {
      return null;
    }
    if (request.action == BridgeAgentAgendaAction.setCompletion &&
        end != null) {
      return null;
    }
    final agenda = BridgeAgentAgenda(
      action: request.action,
      allDay: allDay,
      rrule: request.rrule ?? original?.rrule,
      scope: request.scope,
      occurrenceStart: request.occurrenceStart,
      id: id,
      title: title,
      start: start,
      end: end,
      completed: request.completed,
    );
    final content = AgendaContent(
      kind: end == null ? AgendaKind.task : AgendaKind.event,
      title: title,
      allDay: allDay,
      start: end == null ? null : agentTime(start),
      end: end == null ? null : agentTime(end),
      due: end == null ? agentTime(start) : null,
      location: before?.location,
      notes: before?.notes,
      color: before?.color,
      courseKey: before?.courseKey,
      courseName: before?.courseName,
    );
    final series = await agenda.expand(preview, original, content);
    final targets = [
      if (series == null)
        _local(content)
      else
        for (final row in series.occurrences) _local(fromAgendaContent(row)),
    ];
    final conflicts = await _conflicts(agenda, targets, created, valid);
    if (conflicts == null) return null;
    if (series?.incomplete == true) conflicts.add('部分重复日期未核实');
    return (
      agenda: agenda,
      targets: targets,
      content: content,
      created: created,
      previous: before,
      version: original == null
          ? null
          : (
              original.updatedAt.rfc3339,
              original.rrule,
              original.exdates.map((day) => day.rfc3339).join(','),
            ),
      expectedRule: series?.rule ?? agenda.rrule,
      conflicts: conflicts,
    );
  }

  Future<BridgeAgentReply> prepareBatch(
    List<BridgeAgentAgenda> items,
    AgentHostResourceStore resources,
    Future<bool> Function() valid,
  ) async {
    final batch = <BridgeAgentPrepared>[];
    final created = <BridgeAgendaFact>[];
    final spans = <List<BridgeAgendaFact>>[];
    for (final item in items) {
      if (item.action != BridgeAgentAgendaAction.create) return _ineligible;
      final resolved = await _resolve(item, valid, created);
      if (resolved == null) return _ineligible;
      spans.add(resolved.targets);
      final reply = _prepared(resolved, resources);
      batch.add(reply.prepared!);
    }
    reviewBatchSeries(batch, spans);
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.prepared,
      preparedBatch: batch,
    );
  }

  Future<BridgeAgentReply> prepare(
    BridgeAgentAgenda request,
    AgentHostResourceStore resources,
    Future<bool> Function() valid,
  ) async {
    if (request.schoolSource != null) {
      return AgendaOverlayChange.prepare(service, request, resources);
    }
    final state = await _resolve(request, valid);
    return state == null ? _ineligible : _prepared(state, resources);
  }

  static const _ineligible = BridgeAgentReply(
    kind: BridgeAgentReplyKind.prepared,
    error: BridgeAgentHostError.ineligible,
  );

  BridgeAgentReply _prepared(
    _Prepared state,
    AgentHostResourceStore resources,
  ) {
    final item = state.agenda;
    final operation = switch (item.action) {
      BridgeAgentAgendaAction.create => '创建${item.end == null ? '待办' : '日程'}',
      BridgeAgentAgendaAction.update => '更新本机日程',
      BridgeAgentAgendaAction.delete => '删除本机日程',
      BridgeAgentAgendaAction.setCompletion =>
        item.completed! ? '标为已完成' : '恢复为未完成',
      BridgeAgentAgendaAction.setOverlay ||
      BridgeAgentAgendaAction.clearOverlay => throw const FormatException(
        '缺少学校事项',
      ),
    };
    final consequence = [
      operation,
      if (item.scope != null) item.rangeLabel,
      ?state.expectedRule,
    ].join(' · ');
    final target = item.action == BridgeAgentAgendaAction.update
        ? '${_label(state.previous!)} → ${_label(state.content)}'
        : _label(state.content);
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.prepared,
      prepared: BridgeAgentPrepared(
        agenda: item,
        hostResourceToken: resources.put(state),
        confirmation: BridgeAgentConfirmation(
          target: target,
          conflicts: [...state.conflicts],
          consequence: consequence,
        ),
      ),
    );
  }

  String _label(AgendaContent content) {
    final start = agendaStamp(content.start ?? content.due);
    final end = agendaStamp(content.end);
    return '${content.title} · ${content.allDay ? '全天（结束日不含） ' : ''}$start${end == null ? '' : ' 至 $end'}';
  }

  BridgeAgendaFact _local(AgendaContent content) => BridgeAgendaFact(
    title: content.title,
    start: agendaStamp(content.start ?? content.due) ?? '',
    end: agendaStamp(content.end),
    inactive: false,
  );

  Object? _content(AgendaContent? value) => value == null
      ? null
      : (
          value.kind,
          value.title,
          value.location,
          value.notes,
          value.color,
          value.courseKey,
          value.courseName,
          value.start?.rfc3339,
          value.end?.rfc3339,
          value.due?.rfc3339,
          value.allDay,
        );

  Future<BridgeAgentReceipt?> _verify(_Prepared state, String id) async {
    final item = state.agenda;
    final row = await service.get(id);
    if (item.action == BridgeAgentAgendaAction.delete) {
      if (!item.deleted(row)) return null;
    } else {
      if (row == null ||
          row.deletedAt != null ||
          row.id != id ||
          row.rrule != state.expectedRule) {
        return null;
      }
      final content = item.scope == 'this' || item.completed != null
          ? item.before(row)
          : row.content;
      if (_content(content) != _content(state.content)) return null;
      if (item.completed != null) {
        final mark = row.completions
            .where(
              (mark) =>
                  row.rrule == null || mark.recurrenceId == item.at!.rfc3339,
            )
            .singleOrNull;
        if (mark == null || (mark.completedAt != null) != item.completed) {
          return null;
        }
      }
    }
    return BridgeAgentReceipt(
      agendaId: id,
      start: item.start,
      end: item.end,
      occurrenceStart: item.rrule == null
          ? null
          : item.scope == 'this' || item.completed != null
          ? item.occurrenceStart
          : item.start,
    );
  }

  Future<String> _apply(_Prepared state, Future<bool> Function() valid) async {
    final item = state.agenda;
    final now = agendaTime(campusDate(clock.now()));
    switch (item.action) {
      case BridgeAgentAgendaAction.create:
        return (await service.create(
          AgendaDraft(content: state.content, rrule: item.rrule, exdates: []),
          now,
          beforeWrite: valid,
        )).id;
      case BridgeAgentAgendaAction.update:
        return await service.edit(
              item.id!,
              item.editScope,
              item.at,
              state.content,
              item.rrule,
              now,
              beforeWrite: valid,
            ) ??
            item.id!;
      case BridgeAgentAgendaAction.delete:
        await service.delete(
          item.id!,
          item.editScope,
          item.at,
          now,
          beforeWrite: valid,
        );
      case BridgeAgentAgendaAction.setCompletion:
        await service.complete(
          item.id!,
          item.at ?? state.content.due,
          item.completed!,
          now,
          beforeWrite: valid,
        );
      case BridgeAgentAgendaAction.setOverlay ||
          BridgeAgentAgendaAction.clearOverlay:
        throw const FormatException('缺少学校事项');
    }
    return item.id!;
  }

  Future<BridgeAgentReply> submit(
    BridgeAgentHostCall call,
    AgentHostResourceStore resources,
    Future<bool> Function() valid,
  ) async {
    const rejected = BridgeAgentReply(
      kind: BridgeAgentReplyKind.submitted,
      outcome: BridgeWriteOutcome(
        kind: BridgeWriteOutcomeKind.rejected,
        reason: '准备状态已变化，请重新确认',
      ),
    );
    if (call.hostResourceToken == null) {
      return rejected;
    }
    final overlay = resources.take<AgendaOverlayChange>(
      call.hostResourceToken!,
    );
    if (overlay != null) {
      if (overlay.request != call.agenda) return rejected;
      return overlay.submit(service, valid, changed);
    }
    final state = resources.take<_Prepared>(call.hostResourceToken!);
    if (state == null || state.agenda != call.agenda) return rejected;
    final latest = await _resolve(state.agenda, valid, state.created);
    if (latest == null ||
        state.version != latest.version ||
        state.expectedRule != latest.expectedRule ||
        _content(state.previous) != _content(latest.previous) ||
        !listEquals(state.conflicts, latest.conflicts) ||
        latest.agenda != state.agenda) {
      return rejected;
    }
    final id = await _apply(latest, valid);
    changed?.call();
    final receipt = await _verify(state, id);
    if (receipt != null) {
      state.created?.addAll(
        state.targets.map(
          (target) => BridgeAgendaFact(
            id: id,
            title: target.title,
            start: target.start,
            end: target.end,
            inactive: false,
          ),
        ),
      );
    }
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.submitted,
      outcome: BridgeWriteOutcome(
        kind: receipt == null
            ? BridgeWriteOutcomeKind.unknown
            : BridgeWriteOutcomeKind.verified,
        receipt: receipt,
      ),
    );
  }
}
