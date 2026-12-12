import 'package:clock/clock.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/agenda/models.dart';
import '../store/resource_store.dart';
import 'assistant_schedule.dart';

/// 每个复习时段单独交付一次，普通指令只交付一项。回调绑定最初的日程服务，不能在等待期间改用新账号。
final class AssistantAgendaHost {
  AssistantAgendaHost(
    this.service,
    this.turn,
    this.valid,
    this.changed, {
    this.route,
    this.term = '',
    this.store,
    this.refresh,
    this.onEvent,
  });
  final ConnectionMode? route;
  final String term;
  final ResourceStore? store;
  final CalendarRefresh? refresh;
  final AiEventSink? onEvent;
  final AgendaService? service;
  final AiAgendaTurn turn;
  final Future<bool> Function() valid;
  final void Function() changed;
  final _delivered = <String>{};

  Future<BridgeAiAgendaReply> call(BridgeAiAgendaRequest request) async {
    final api = service;
    try {
      if (!await valid() || api == null) return _reply();
      switch (request.action) {
        case BridgeAiAgendaAction.get_:
          final item = await api.get(request.id!);
          if (item == null ||
              item.rrule != null ||
              item.deletedAt != null ||
              item.exdates.isNotEmpty ||
              item.overrides.isNotEmpty ||
              !await valid()) {
            return _reply();
          }
          return _reply(item: _single(item));
        case BridgeAiAgendaAction.find:
          final ids = await _find(api, request.date!, request.title!);
          return _reply(ids: await valid() ? ids : []);
        case BridgeAiAgendaAction.confirm:
        case BridgeAiAgendaAction.reviewConflicts:
          final accepted = await _review(api, request);
          return _reply(confirmed: await valid() && accepted);
        case BridgeAiAgendaAction.apply:
          final selection = turn.selection;
          final key = request.id ?? request.after?.start?.rfc3339 ?? 'single';
          final count = selection?.numbers.length ?? request.batchSize ?? 1;
          if (count > 31 ||
              _delivered.length >= count ||
              !_delivered.add(key)) {
            return _reply(unknown: true);
          }
          onEvent?.call(AiActivity.agenda, AiPhase.submitting);
          return await _apply(api, request);
      }
    } on Object {
      return _reply(
        unknown:
            request.action == BridgeAiAgendaAction.apply &&
            _delivered.isNotEmpty,
      );
    }
  }

  // 冲突详情只在本机展示。查询使用日程页相同的已展开个人事项和学校缓存。
  Future<bool> _review(AgendaService api, BridgeAiAgendaRequest request) async {
    final before = request.before == null
        ? null
        : fromAgendaContent(request.before!);
    final after = request.after == null
        ? null
        : fromAgendaContent(request.after!);
    final full = request.action == BridgeAiAgendaAction.reviewConflicts;
    Future<bool> confirm() {
      onEvent?.call(AiActivity.agenda, AiPhase.confirmation);
      return turn.confirm(before, after);
    }

    if (after == null || after.kind == AgendaKind.task) {
      return full || await confirm();
    }
    final start = agendaValue(after.start)!;
    final end = agendaValue(after.end)!;
    final range = BykcCourseInterval(start, end);
    final conflicts = <AgendaEntry>[];
    var incomplete = false;
    try {
      final result = await assistantSchedule(
        api,
        store,
        scope: (route: route, term: term),
        from: agendaDate(start),
        to: agendaDate(
          agendaDay(
            end.subtract(const Duration(microseconds: 1)),
          ).add(const Duration(days: 1)),
        ),
        refresh: refresh,
        valid: valid,
      );
      incomplete =
          result.schoolCacheFailure != null ||
          missingCalendar(result).isNotEmpty;
      for (final row in result.entries) {
        if (row.hidden ||
            row.completed ||
            row.local?.content.kind == AgendaKind.task ||
            (request.id != null && row.local?.itemId == request.id)) {
          continue;
        }
        final a = agendaStart(row), b = agendaEnd(row);
        if (a != null &&
            b != null &&
            range.overlaps(BykcCourseInterval(a, b))) {
          conflicts.add(row);
        }
      }
    } on AgendaException {
      incomplete = true;
    }
    if (!await valid()) return false;
    if (conflicts.isEmpty && !incomplete) {
      return full || await confirm();
    }
    final review = turn.review;
    if (review == null) return !full && await confirm();
    onEvent?.call(AiActivity.agenda, AiPhase.confirmation);
    return review(before, after, conflicts, incomplete);
  }

  Future<BridgeAiAgendaReply> _apply(
    AgendaService api,
    BridgeAiAgendaRequest request,
  ) async {
    final now = agendaTime(campusDate(clock.now()));
    final id = request.id;
    final content = request.after;
    String applied;
    try {
      if (id == null) {
        final draft = AgendaDraft(
          content: fromAgendaContent(content!),
          exdates: [],
        );
        applied = (await api.create(draft, now, beforeWrite: valid)).id;
      } else {
        if (content == null) {
          await api.delete(
            id,
            AgendaEditScope.all,
            null,
            now,
            beforeWrite: valid,
          );
        } else {
          await api.edit(
            id,
            AgendaEditScope.all,
            null,
            fromAgendaContent(content),
            null,
            now,
            beforeWrite: valid,
          );
        }
        applied = id;
      }
    } on AgendaException catch (e) {
      return _reply(
        unknown:
            e.failure == AgendaFailure.unavailable ||
            e.failure == AgendaFailure.superseded,
      );
    }
    changed();
    return _reply(applied: applied);
  }

  Future<List<String>> _find(
    AgendaService api,
    String date,
    String title,
  ) async {
    final result = await api.queryLocal(
      AgendaQuery(
        route: ConnectionMode.direct,
        term: '',
        from: date,
        to: agendaDate(
          DateTime.parse('${date}T00:00:00Z').add(const Duration(days: 1)),
        ),
        now: agendaTime(campusDate(clock.now())),
        includeHidden: true,
        ygdkEnabled: false,
        ygdkWeekDone: false,
        ygdkTermDone: false,
      ),
    );
    return [
      for (final row in result.entries)
        if (row.local case final item?)
          if (item.content.title == title) item.itemId,
    ];
  }

  BridgeAgendaItem _single(AgendaItem item) => BridgeAgendaItem(
    id: item.id,
    content: toAgendaContent(item.content),
    exdates: [],
    overrides: [],
    completions: [
      for (final c in item.completions)
        BridgeAgendaCompletion(
          recurrenceId: c.recurrenceId,
          completedAt: c.completedAt == null
              ? null
              : toAgendaTime(c.completedAt!),
        ),
    ],
    createdAt: toAgendaTime(item.createdAt),
    updatedAt: toAgendaTime(item.updatedAt),
    locallyModified: item.locallyModified,
  );

  BridgeAiAgendaReply _reply({
    BridgeAgendaItem? item,
    List<String> ids = const [],
    bool confirmed = false,
    String? applied,
    bool unknown = false,
  }) => BridgeAiAgendaReply(
    item: item,
    ids: ids,
    confirmed: confirmed,
    appliedId: applied,
    unknown: unknown,
  );
}
