import 'package:ubaa_bindings/ubaa_bindings.dart'
    show BridgeAiBusiness, BridgeRecordState, BridgeRecordTopic;
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../bridge/bridge_adapter.dart';
import '../../store/resource_keys.dart';
import '../../store/resource_slot.dart';
import '../../store/resource_store.dart';
import 'intent.dart';

class RecordRevoked implements Exception {}

class RecordRead {
  RecordRead(
    this.store,
    this.client,
    this.selection,
    this.owner,
    this.valid, {
    this.force = false,
  });
  final bool force;
  DateTime? expires;
  void action(BridgeAiBusiness op, Object key) {
    (selection.keys[rows.length] ??= {})[op] = key;
  }

  void file(AiFileReference ref, Iterable<BridgeAiBusiness> ops) {
    if (ref.id.isEmpty || ref.title.isEmpty) return;
    for (final op in ops) {
      action(op, ref);
    }
  }

  final ResourceStore store;
  final BridgeSessionClient client;
  final RecordScope selection;
  BridgeRecordTopic get kind => selection.kind;
  final String owner;
  final Future<bool> Function() valid;
  AiReadTopic get topic => selection.topic!;
  final rows = <AiCardRow>[];
  final coverage = <String>{};
  String? note;
  bool stale = false, partial = false, failed = false, choose = false;
  String range = '';
  BridgeRecordState get state => failed
      ? BridgeRecordState.unavailable
      : stale
      ? BridgeRecordState.stale
      : partial
      ? BridgeRecordState.partial
      : choose
      ? BridgeRecordState.needsSelection
      : rows.isEmpty
      ? BridgeRecordState.empty
      : BridgeRecordState.shown;
  AiToolCard card() => AiToolCard(
    title: selection.title,
    range: range,
    rows: rows,
    coverage: [
      ...coverage,
      if (stale) '资料已过期',
      if (partial) '仅有部分资料',
      if (failed) '不可用',
    ],
    unknown: failed || partial || stale,
    note: note,
  );
  void unavailable(String message) {
    failed = true;
    note = message;
  }

  void add(String title, String detail, {String? location, String? source}) =>
      rows.add((
        title: title,
        timing: detail,
        location: location,
        source: source,
      ));
  bool matches(Iterable<String?> parts) => selection.matches(parts);

  Future<void> check() async {
    if (!await valid()) throw RecordRevoked();
  }

  void observe(DateTime at, Duration ttl) {
    final end = at.add(ttl);
    if (expires == null || end.isBefore(expires!)) expires = end;
    if (store.currentTimestamp().difference(at) > ttl) stale = true;
    coverage.add('更新于 ${at.toLocal().toString().split('.').first}');
  }

  void evidence(DataEvidence? info, Duration ttl) {
    if (info == null) return;
    if (info.accountId.isNotEmpty && info.accountId != owner) {
      throw RecordRevoked();
    }
    observe(info.fetchedAt, ttl);
    partial |= !info.complete;
    coverage.add(switch (info.origin) {
      DataOrigin.persisted => '本机缓存',
      DataOrigin.mixed => '缓存与在线结果',
      DataOrigin.online => '学校在线读取',
    });
  }

  Future<T?> slot<T>(
    ResourceSlot<T> slot,
    Future<void> Function() refresh,
  ) async {
    await check();
    if (force ||
        !slot.value.hasData ||
        slot.isStale(store.currentTimestamp())) {
      await refresh();
    } else {
      coverage.add('本机会话资料');
    }
    await check();
    final value = slot.value;
    final data = value.data;
    if (data == null) {
      unavailable('没有可用资料，请在对应功能页核对。');
      return null;
    }
    if (value.issue != null) coverage.add('刷新失败');
    stale |= value.issue != null || slot.isStale(store.currentTimestamp());
    if (value.updatedAt case final time?) observe(time, slot.staleTime);
    if (data is FeatureResult) {
      evidence(data.evidence, slot.staleTime);
      if (data.error != null) {
        if (data.details.isEmpty && data.overview == null) {
          unavailable('读取失败，请在功能页核对。');
          return null;
        }
        partial = true;
      }
      if (data.pagination case final page? when selection.explicitPage) {
        coverage.add('第 ${page.page} 页，仅筛选本页');
      }
    }
    return data;
  }

  Future<T?> core<T>(CoreSlotId id, ResourceSlot<T> target) => slot(
    target,
    () => store.refreshCoreSlot(id, userInitiated: false, forceRefresh: force),
  );
  Future<T?> dynamicRead<T>(DynamicResourceKey key) => slot(
    store.dynamicSlot<T>(key),
    () => store.refreshDynamicSlot<T>(key, forceRefresh: force),
  );
  Future<FeatureResult?> feature(DynamicResourceKey key) =>
      dynamicRead<FeatureResult>(key);

  /// 明确指定页时只查该页；跨页筛选沿用学校分页和同一路线，缺页不能证明没有结果。
  Stream<FeatureResult> pages(
    DynamicResourceKey Function(int) key, {
    bool all = false,
  }) async* {
    ConnectionMode? route;
    var page = selection.page;
    while (true) {
      final data = await feature(key(page));
      if (data == null) return;
      final paging = data.pagination;
      if (paging != null && paging.page != page ||
          page > selection.page && data.resolvedRoute != route) {
        partial = true;
        return;
      }
      route = data.resolvedRoute;
      range = selection.explicitPage ? '第 $page 页' : '已查 $page 页';
      yield data;
      if (selection.explicitPage ||
          paging == null ||
          !(paging.hasMore ?? page < paging.effectiveTotalPages)) {
        return;
      }
      if (!all || data.details.isEmpty) {
        partial = true;
        return;
      }
      page++;
    }
  }
}
