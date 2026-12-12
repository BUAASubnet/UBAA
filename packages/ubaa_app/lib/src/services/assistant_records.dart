import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BridgeRecordState,
        BridgeRecordQuery,
        BridgeRecordSpan,
        BridgeRecordTopic;
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/bridge_adapter.dart';
import '../bridge/live_bridge_adapter.dart';
import '../store/resource_keys.dart';
import '../store/resource_slot.dart';
import '../store/resource_store.dart';
import 'records/intent.dart';

part 'records/academic.dart';
part 'records/assignments.dart';
part 'records/life.dart';
part 'records/selection.dart';

/// 读取同一个登录作用域的业务槽。只有枚举状态返回 Rig，卡片在本机直接交付。
final class AssistantRecords {
  const AssistantRecords(this.store, this.client);
  final ResourceStore store;
  final BridgeSessionClient client;

  Future<BridgeRecordState> read(
    AiRecordSelection selection, {
    required String owner,
    required Future<bool> Function() valid,
    required void Function(AiToolCard) deliver,
  }) async {
    final epoch = store.sessionGeneration;
    final scope = store.accountScopeSnapshot;
    bool current() =>
        !store.isDisposed &&
        store.sessionGeneration == epoch &&
        identical(store.activeBridgeClient, client) &&
        (client is! LiveBridgeSessionClient ||
            (client as LiveBridgeSessionClient).accountId == owner);
    Future<bool> check() async => current() && await valid() && current();
    final query = _Read(store, client, selection, owner, check);
    try {
      if (!await check()) return BridgeRecordState.cancelled;
      final feature = selection.topic.feature;
      if (feature != null && !featureAudience(feature).matches(scope)) {
        query.unavailable('当前账号或校区不适用，请在功能页核对。');
      } else if (selection.page < 1 ||
          selection.filter.length > 100 ||
          selection.term.length > 64) {
        query.unavailable('请核对本机筛选条件。');
      } else {
        await query.execute();
      }
    } on _Revoked {
      return BridgeRecordState.cancelled;
    } on Object {
      query.unavailable('读取失败，请在对应功能页重试。');
    }
    try {
      if (!await check()) return BridgeRecordState.cancelled;
      deliver(query.card());
      return query.state;
    } on Object {
      return BridgeRecordState.cancelled;
    }
  }
}

class _Revoked implements Exception {}

class _Read {
  _Read(this.store, this.client, this.selection, this.owner, this.valid);
  final ResourceStore store;
  final BridgeSessionClient client;
  final AiRecordSelection selection;
  final String owner;
  final Future<bool> Function() valid;
  AiReadTopic get topic => selection.topic;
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
    title: topic.label,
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
  bool matches(Iterable<String?> parts) {
    final haystack = parts.whereType<String>().join(' ').toLowerCase();
    return selection.filter
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .every(haystack.contains);
  }

  Future<void> check() async {
    if (!await valid()) throw _Revoked();
  }

  void observe(DateTime at, Duration ttl) {
    if (store.currentTimestamp().difference(at) > ttl) stale = true;
    coverage.add('更新于 ${at.toLocal().toString().split('.').first}');
  }

  void evidence(DataEvidence? info, Duration ttl) {
    if (info == null) return;
    if (info.accountId.isNotEmpty && info.accountId != owner) throw _Revoked();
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
    if (!slot.value.hasData || slot.isStale(store.currentTimestamp())) {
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
      if (data.pagination case final page?) {
        coverage.add('第 ${page.page} 页，仅筛选本页');
      }
    }
    return data;
  }

  Future<T?> core<T>(CoreSlotId id, ResourceSlot<T> target) => slot(
    target,
    () => store.refreshCoreSlot(id, userInitiated: false, forceRefresh: false),
  );
  Future<T?> dynamicRead<T>(DynamicResourceKey key) =>
      slot(store.dynamicSlot<T>(key), () => store.refreshDynamicSlot<T>(key));
  Future<FeatureResult?> feature(DynamicResourceKey key) =>
      dynamicRead<FeatureResult>(key);

  Future<void> execute() => switch (topic) {
    AiReadTopic.grades => grades(),
    AiReadTopic.boya => boya(BykcCoursesKey(page: selection.page, all: true)),
    AiReadTopic.boyaChosen => boya(null),
    AiReadTopic.boyaProgress => boya(const BykcStatisticsKey()),
    AiReadTopic.course => course(),
    AiReadTopic.spoc ||
    AiReadTopic.judge ||
    AiReadTopic.judgeAll => assignment(),
    AiReadTopic.profile => profile(),
    AiReadTopic.card || AiReadTopic.mail || AiReadTopic.network => metrics(),
    AiReadTopic.finance => finance(),
    AiReadTopic.health => health(),
    AiReadTopic.loans => loans(),
    AiReadTopic.ihome ||
    AiReadTopic.ihomePublic ||
    AiReadTopic.notices => ihome(),
    AiReadTopic.seats => records(LibbookBookingsKey(page: selection.page)),
    AiReadTopic.rooms || AiReadTopic.hangzhou => records(
      CgyyOrdersKey(
        page: selection.page - 1,
        hangzhou: topic == AiReadTopic.hangzhou,
      ),
    ),
    AiReadTopic.exercise => records(YgdkRecordsKey(page: selection.page)),
  };
}

String _number(num? n) =>
    n == null ? '未提供' : n.toString().replaceFirst(RegExp(r'\.0$'), '');
String _join(Iterable<String?> values) =>
    values.whereType<String>().where((v) => v.trim().isNotEmpty).join(' · ');
