import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../store/resource_store.dart';
import '../../assistant_schedule.dart';
import '../host_resources.dart';

typedef _Prepared = ({
  BridgeAgentAgenda agenda,
  AgendaContent content,
  AgendaContent? previous,
  String? version,
  List<String> conflicts,
  Map<String, BridgeAgentAgenda>? created,
});

String? _stamp(AgendaTime? time) =>
    agendaValue(time)?.toIso8601String().substring(0, 19);
AgendaTime _time(String stamp) =>
    AgendaTime(rfc3339: '$stamp+08:00', timezone: 'Asia/Shanghai');

final class AgentAgendaAdapter {
  AgentAgendaAdapter(
    this.service, {
    this.store,
    this.changed,
    this.route,
    this.review = reviewAgentAgenda,
  });
  final BridgeAgendaReview Function({
    required BridgeAgendaFact target,
    required List<BridgeAgendaFact> rows,
    required List<BridgeAgendaFact> created,
  })
  review;
  final AgendaService service;
  final ResourceStore? store;
  final void Function()? changed;
  final ConnectionMode? route;

  Future<List<String>?> _conflicts(
    BridgeAgentAgenda agenda,
    Map<String, BridgeAgentAgenda>? created,
    Future<bool> Function() valid,
  ) async {
    if (agenda.action == BridgeAgentAgendaAction.delete ||
        agenda.action == BridgeAgentAgendaAction.setCompletion) {
      return [];
    }
    final start = DateTime.parse('${agenda.start}Z');
    final end = agenda.end == null
        ? start.add(const Duration(seconds: 1))
        : DateTime.parse('${agenda.end}Z');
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
    final resultReview = review(
      target: _target(agenda),
      rows: [
        for (final entry in result.entries)
          if (_fact(entry) case final fact?) fact,
      ],
      created: [
        if (created != null)
          for (final prior in created.entries) _target(prior.value, prior.key),
      ],
    );
    if (agenda.action == BridgeAgentAgendaAction.create &&
        resultReview.matches.isNotEmpty)
      return null;
    return [
      ...resultReview.conflicts,
      if (result.schoolCacheFailure != null ||
          missingCalendar(result, store).isNotEmpty)
        '部分学校日程未核实',
    ];
  }

  BridgeAgendaFact _target(BridgeAgentAgenda item, [String? id]) =>
      BridgeAgendaFact(
        id: id ?? item.id,
        title: item.title!,
        start: item.start!,
        end: item.end,
        inactive: false,
      );

  BridgeAgendaFact? _fact(AgendaEntry entry) {
    final feature = entry.school?.navigation.feature;
    if (feature != null &&
        feature != AgendaFeature.schedule &&
        feature != AgendaFeature.exam &&
        feature != AgendaFeature.cgyy)
      return null;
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

  Future<_Prepared?> _resolve(
    BridgeAgentAgenda request,
    Future<bool> Function() valid, [
    Map<String, BridgeAgentAgenda>? created,
  ]) async {
    final id = request.id;
    final original = id == null ? null : await service.get(id);
    if (request.action != BridgeAgentAgendaAction.create &&
        (original == null ||
            original.id != id ||
            original.deletedAt != null ||
            original.rrule != null ||
            original.content.allDay)) {
      return null;
    }
    final before = original?.content;
    final title = request.title ?? before?.title;
    final start = request.start ?? _stamp(before?.start ?? before?.due);
    final end = request.end ?? _stamp(before?.end);
    if (start == null ||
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
      id: id,
      title: title,
      start: start,
      end: end,
      completed: request.completed,
    );
    final content = AgendaContent(
      kind: end == null ? AgendaKind.task : AgendaKind.event,
      title: title,
      allDay: false,
      start: end == null ? null : _time(start),
      end: end == null ? null : _time(end),
      due: end == null ? _time(start) : null,
      location: before?.location,
      notes: before?.notes,
      color: before?.color,
      courseKey: before?.courseKey,
      courseName: before?.courseName,
    );
    final conflicts = await _conflicts(agenda, created, valid);
    if (conflicts == null) return null;
    return (
      agenda: agenda,
      content: content,
      created: created,
      previous: before,
      version: original?.updatedAt.rfc3339,
      conflicts: conflicts,
    );
  }

  Future<BridgeAgentReply> prepareBatch(
    List<BridgeAgentAgenda> items,
    AgentHostResourceStore resources,
    Future<bool> Function() valid,
  ) async {
    final batch = <BridgeAgentPrepared>[];
    final created = <String, BridgeAgentAgenda>{};
    for (final item in items) {
      if (item.action != BridgeAgentAgendaAction.create) {
        return const BridgeAgentReply(
          kind: BridgeAgentReplyKind.prepared,
          error: BridgeAgentHostError.ineligible,
        );
      }
      final reply = await prepare(item, resources, valid, created: created);
      final state = reply.prepared;
      if (state == null) return reply;
      batch.add(state);
    }
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.prepared,
      preparedBatch: batch,
    );
  }

  Future<BridgeAgentReply> prepare(
    BridgeAgentAgenda request,
    AgentHostResourceStore resources,
    Future<bool> Function() valid, {
    Map<String, BridgeAgentAgenda>? created,
  }) async {
    final state = await _resolve(request, valid, created);
    if (state == null) {
      return const BridgeAgentReply(
        kind: BridgeAgentReplyKind.prepared,
        error: BridgeAgentHostError.ineligible,
      );
    }
    final item = state.agenda;
    final consequence = switch (item.action) {
      BridgeAgentAgendaAction.create => '创建${item.end == null ? '待办' : '日程'}',
      BridgeAgentAgendaAction.update => '更新本机日程',
      BridgeAgentAgendaAction.delete => '删除本机日程',
      BridgeAgentAgendaAction.setCompletion =>
        item.completed! ? '标为已完成' : '恢复为未完成',
    };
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
          conflicts: state.conflicts,
          consequence: consequence,
        ),
      ),
    );
  }

  String _label(AgendaContent content) {
    final start = _stamp(content.start ?? content.due);
    final end = _stamp(content.end);
    return '${content.title} · $start${end == null ? '' : ' 至 $end'}';
  }

  BridgeAgendaFact _local(String id, AgendaContent content) => BridgeAgendaFact(
    id: id,
    title: content.title,
    start: _stamp(content.start ?? content.due) ?? '',
    end: _stamp(content.end),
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

  Future<BridgeAgentReceipt?> _verify(BridgeAgentAgenda item, String id) async {
    final row = await service.get(id);
    if (item.action == BridgeAgentAgendaAction.delete) {
      if (row != null && row.deletedAt == null) return null;
    } else {
      if (row == null ||
          row.id != id ||
          row.deletedAt != null ||
          review(
                target: _target(item),
                rows: [_local(id, row.content)],
                created: const [],
              ).matches.singleOrNull !=
              id) {
        return null;
      }
      if (item.completed != null &&
          row.completions.any((mark) => mark.completedAt != null) !=
              item.completed) {
        return null;
      }
    }
    return BridgeAgentReceipt(agendaId: id, start: item.start, end: item.end);
  }

  Future<BridgeAgentReply> check(BridgeAgentAgenda item) async {
    var id = item.id;
    if (id == null && item.action == BridgeAgentAgendaAction.create) {
      final day = DateTime.parse('${item.start}Z');
      final data = await service.queryLocal(
        AgendaQuery(
          route: ConnectionMode.direct,
          term: '',
          from: agendaDate(day),
          to: agendaDate(day.add(const Duration(days: 1))),
          now: agendaTime(campusDate(clock.now())),
          includeHidden: true,
          ygdkEnabled: false,
          ygdkWeekDone: false,
          ygdkTermDone: false,
        ),
      );
      id = review(
        target: _target(item),
        rows: [
          for (final entry in data.entries)
            if (entry.local case final local?)
              _local(local.itemId, local.content),
        ],
        created: const [],
      ).matches.singleOrNull;
    }
    final receipt = id == null ? null : await _verify(item, id);
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.read,
      checked: receipt,
      error: receipt == null ? BridgeAgentHostError.unavailable : null,
    );
  }

  Future<String> _apply(_Prepared state, Future<bool> Function() valid) async {
    final item = state.agenda;
    final now = agendaTime(campusDate(clock.now()));
    switch (item.action) {
      case BridgeAgentAgendaAction.create:
        return (await service.create(
          AgendaDraft(content: state.content, exdates: []),
          now,
          beforeWrite: valid,
        )).id;
      case BridgeAgentAgendaAction.update:
        return await service.edit(
              item.id!,
              AgendaEditScope.all,
              null,
              state.content,
              null,
              now,
              beforeWrite: valid,
            ) ??
            item.id!;
      case BridgeAgentAgendaAction.delete:
        await service.delete(
          item.id!,
          AgendaEditScope.all,
          null,
          now,
          beforeWrite: valid,
        );
      case BridgeAgentAgendaAction.setCompletion:
        await service.complete(
          item.id!,
          null,
          item.completed!,
          now,
          beforeWrite: valid,
        );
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
    final state = resources.take<_Prepared>(call.hostResourceToken!);
    if (state == null || state.agenda != call.agenda) return rejected;
    final latest = await _resolve(state.agenda, valid, state.created);
    if (latest == null ||
        state.version != latest.version ||
        _content(state.previous) != _content(latest.previous) ||
        !listEquals(state.conflicts, latest.conflicts) ||
        latest.agenda != state.agenda) {
      return rejected;
    }
    final id = await _apply(latest, valid);
    changed?.call();
    final receipt = await _verify(state.agenda, id);
    if (receipt != null) state.created?[id] = state.agenda;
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
