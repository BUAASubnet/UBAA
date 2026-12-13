part of '../../task_business.dart';

extension on TaskBusiness {
  // 只查原单是否已经进入学校日程；可用时段由 Rust 核对。
  Future<bool> _alreadyAdded(AgendaService api) async {
    final order = _checkedOrder!;
    final result = await api.query(
      AgendaQuery(
        route: order.route,
        term: resources!.currentAgendaTerm,
        from: order.date,
        to: agendaDate(
          DateTime.parse(
            '${order.date}T00:00:00Z',
          ).add(const Duration(days: 1)),
        ),
        now: agendaTime(campusDate(clock.now())),
        includeHidden: true,
        ygdkEnabled: false,
        ygdkWeekDone: false,
        ygdkTermDone: false,
      ),
    );
    if (result.entries.any(
      (entry) =>
          entry.school?.navigation.feature == AgendaFeature.cgyy &&
          entry.school?.navigation.orderId == order.id,
    )) {
      return true;
    }
    final source = result.sources
        .where((s) => s.feature == AgendaFeature.cgyy)
        .singleOrNull;
    if (result.schoolCacheFailure != null ||
        source == null ||
        source.missingScopes.isNotEmpty ||
        source.unprojectableCount != 0 ||
        source.observations.isEmpty ||
        source.observations.any(
          (v) => v.scope.route != order.route || scheduleExpired(v),
        )) {
      throw const AgendaException(AgendaFailure.unavailable);
    }
    return false;
  }

  Future<BridgeTaskResult> _create(
    _Reviewed ready,
    BusinessCurrent current,
  ) async {
    final api = ready.agenda!;
    final store = resources!;
    final content = ready.action.content!;
    Future<bool> valid() async =>
        await current() &&
        identical(store.agendaService, api) &&
        api.accountGeneration == ready.generation;
    const unknown = BridgeTaskResult(outcome: BridgeTaskOutcome.unknown);
    var handedOff = false;
    var createdItem = false;
    try {
      final created = await api.create(
        AgendaDraft(content: fromAgendaContent(content), exdates: const []),
        agendaTime(campusDate(clock.now())),
        beforeWrite: () async => handedOff = await valid(),
      );
      createdItem = true;
      if (!await valid()) return unknown;
      store.notifyAgendaChanged();
      final item = await api.get(created.id);
      if (item == null ||
          item.id != created.id ||
          item.deletedAt != null ||
          toAgendaContent(item.content) != content ||
          item.rrule != null ||
          item.exdates.isNotEmpty ||
          item.overrides.isNotEmpty ||
          item.completions.isNotEmpty) {
        return unknown;
      }
      return BridgeTaskResult(
        outcome: BridgeTaskOutcome.created,
        agendaItem: BridgeAgendaItem(
          id: item.id,
          content: toAgendaContent(item.content),
          exdates: const [],
          overrides: const [],
          completions: const [],
          createdAt: toAgendaTime(item.createdAt),
          updatedAt: toAgendaTime(item.updatedAt),
          locallyModified: item.locallyModified,
        ),
      );
    } on AgendaException catch (e) {
      if (createdItem ||
          handedOff &&
              (e.failure == AgendaFailure.unavailable ||
                  e.failure == AgendaFailure.superseded)) {
        return unknown;
      }
      return const BridgeTaskResult(outcome: BridgeTaskOutcome.notSent);
    }
  }
}
