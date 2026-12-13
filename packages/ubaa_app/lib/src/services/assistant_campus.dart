import 'dart:async' show FutureOr;

import 'package:clock/clock.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/live_bridge_adapter.dart';
import '../store/resource_keys.dart';
import '../store/resource_store.dart';

/// 只借用当前会话的资源槽，不改变日程页正在查看的学期和周次。
class AssistantCampus {
  AssistantCampus(this.store, this.client);
  final ResourceStore store;
  final LiveBridgeSessionClient client;
  static final _scheduleTtl = CoreSlotId.scheduleWeek.staleTime;

  static BridgeAiCampusInput inputFor(ResourceStore store, AiCampus? campus) {
    final term = store.currentAgendaTerm;
    return BridgeAiCampusInput(
      term: term,
      weeks: _weeks(term, store.scheduleWeeks.value.data),
      scheduleTtlSeconds: _scheduleTtl.inSeconds,
      examTtlSeconds: ExamArrangementKey(term).staleTime.inSeconds,
      spocTtlSeconds: CoreSlotId.spocAssignments.staleTime.inSeconds,
      judgeTtlSeconds: CoreSlotId.judgeSummaries.staleTime.inSeconds,
      campus: switch (campus) {
        AiCampus.xueyuanlu => BridgeAiCampus.xueyuanlu,
        AiCampus.shahe => BridgeAiCampus.shahe,
        AiCampus.hangzhou => BridgeAiCampus.hangzhou,
        null => null,
      },
    );
  }

  Future<void> bind(
    BridgeAiTurn turn,
    String owner,
    AiCampus? campus,
    Future<bool> Function() valid,
    bool Function() current,
  ) async {
    final input = inputFor(store, campus);
    await client.bindAssistantCampus(
      turn: turn,
      owner: owner,
      input: input,
      refresh: refreshForTurn(store, input.term, valid, current),
    );
  }

  static Future<List<BridgeWeek>> Function(BridgeAiRefresh) refreshForTurn(
    ResourceStore store,
    String initialTerm,
    Future<bool> Function() valid,
    bool Function() current,
  ) {
    // 原生端可能沿用初始空学期，也可能回传本轮首次补读到的学期。
    var term = initialTerm;
    return (request) async {
      // 回调不能把宿主异常或学校响应传给模型。刷新后由原生端重新核对覆盖范围。
      try {
        if (!current() ||
            request.term != initialTerm && request.term != term ||
            !await valid()) {
          return [];
        }
        final result = await refresh(store, request, current, boundTerm: term);
        if (!current() || !await valid() || !current()) return [];
        if (term.isEmpty && result.isNotEmpty) term = result.first.term;
        return result;
      } on Object {
        return [];
      }
    };
  }

  static List<BridgeWeek> _weeks(String term, FeatureResult? data) => [
    for (final detail in data?.details ?? const <FeatureDetail>[])
      if (detail.presentation case final WeekPresentation week)
        if (term.isNotEmpty &&
            (week.responseTerm.trim().isEmpty
                        ? week.requestTerm
                        : week.responseTerm)
                    .trim() ==
                term)
          BridgeWeek(
            startDate: week.startDate,
            endDate: week.endDate,
            term: term,
            serialNumber: week.number,
            curWeek: week.current,
            name: detail.title,
          ),
  ];

  static Future<List<BridgeWeek>> refresh(
    ResourceStore store,
    BridgeAiRefresh request,
    bool Function() current, {
    String? boundTerm,
  }) async {
    var term = boundTerm ?? request.term;
    if (term.isEmpty &&
        current() &&
        request.sources.any(
          (s) => s == BridgeAiSource.schedule || s == BridgeAiSource.exam,
        )) {
      await store.refreshCoreSlot(
        CoreSlotId.scheduleWeeks,
        userInitiated: false,
      );
      if (!current()) return [];
      term = store.currentAgendaTerm;
    }
    var weeks = _weeks(term, store.scheduleWeeks.value.data);
    for (final source in request.sources.toSet()) {
      if (!current()) return [];
      switch (source) {
        case BridgeAiSource.personal:
          break;
        case BridgeAiSource.cgyy:
          await refreshOrders(store, current);
        case BridgeAiSource.spoc:
        case BridgeAiSource.judge:
          await store.refreshCoreSlot(
            source == BridgeAiSource.spoc
                ? CoreSlotId.spocAssignments
                : CoreSlotId.judgeSummaries,
            userInitiated: false,
          );
        case BridgeAiSource.exam:
          if (term.isNotEmpty) {
            await store.refreshDynamicSlot<FeatureResult>(
              ExamArrangementKey(term),
              forceRefresh: true,
            );
          }
        case BridgeAiSource.schedule:
          if (term.isEmpty) break;
          final metadata = store.scheduleWeeks.value;
          final updatedAt = metadata.updatedAt;
          if (weeks.isEmpty ||
              metadata.stale ||
              updatedAt == null ||
              clock.now().difference(updatedAt) > _scheduleTtl) {
            final key = ScheduleWeeksKey(term);
            await store.refreshDynamicSlot<FeatureResult>(
              key,
              forceRefresh: true,
            );
            if (!current()) return [];
            final updated = _weeks(
              term,
              store.dynamicSlot<FeatureResult>(key).value.data,
            );
            if (updated.isNotEmpty) weeks = updated;
          }
          for (final week in weeks) {
            if (!current()) return [];
            if (week.startDate.compareTo(request.to) < 0 &&
                week.endDate.compareTo(request.from) >= 0) {
              await store.refreshDynamicSlot<FeatureResult>(
                ScheduleWeekKey(term: term, week: week.serialNumber),
                forceRefresh: true,
              );
            }
          }
      }
    }
    return weeks;
  }

  static bool includesCgyy(ResourceStore? store) => featureAudience(
    FeatureId.cgyy,
  ).matches(store?.accountScopeSnapshot ?? AccountScope.initial);

  // Core 按订单首页声明的页数核对同一路线的缓存。这里只补读列表，不把订单传回助手。
  static Future<bool> refreshOrders(
    ResourceStore store,
    FutureOr<bool> Function() current, {
    ConnectionMode? route,
  }) async {
    var pages = 1;
    for (var page = 0; page < pages; page++) {
      if (!await current() || !includesCgyy(store)) return false;
      final key = CgyyOrdersKey(page: page);
      await store.refreshDynamicSlot<FeatureResult>(key, forceRefresh: true);
      if (!await current()) return false;
      final value = store.dynamicSlot<FeatureResult>(key).value;
      final data = value.data;
      final paging = data?.pagination;
      if (value.issue != null ||
          data == null ||
          data.error != null ||
          data.evidence?.complete == false ||
          data.resolvedRoute == null ||
          route != null && data.resolvedRoute != route ||
          paging == null ||
          paging.page != page + 1) {
        return false;
      }
      if (page == 0) {
        route = data.resolvedRoute;
        pages = paging.effectiveTotalPages;
        if (pages > 1000) return false; // 与 Core 日程查询的页数上限一致。
      } else if (paging.effectiveTotalPages != pages) {
        return false;
      }
    }
    return true;
  }
}

String _source(BridgeAiSource value) => switch (value) {
  BridgeAiSource.schedule => '课表',
  BridgeAiSource.exam => '考试',
  BridgeAiSource.spoc => 'SPOC',
  BridgeAiSource.judge => '希冀',
  BridgeAiSource.personal => '个人日程',
  BridgeAiSource.cgyy => '北京研讨室预约',
};
String _coverage(BridgeAiCoverage value) => switch (value) {
  BridgeAiCoverage.complete => '完整',
  BridgeAiCoverage.missing => '缺失',
  BridgeAiCoverage.partial => '部分可用',
  BridgeAiCoverage.stale => '已过期',
};
AiToolCard projectAiCard(BridgeAiCard card) => AiToolCard(
  title: card.title,
  studyId: card.studyId,
  range: card.range,
  coverage: [
    for (final s in card.sources) '${_source(s.source)}：${_coverage(s.state)}',
  ],
  rows: [
    for (final r in card.rows)
      (
        title: r.title,
        location: r.location,
        timing: r.timing,
        source: r.source == null ? null : _source(r.source!),
      ),
  ],
  unknown: card.unknown,
  note: card.note,
);
