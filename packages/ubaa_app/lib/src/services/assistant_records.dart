import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BridgeAiBusiness,
        BridgeAiTurn,
        BridgeRecordState,
        BridgeRecordQuery,
        BridgeRecordTopic;
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/bridge_adapter.dart';
import '../bridge/live_bridge_adapter.dart';
import '../store/resource_keys.dart';
import '../store/resource_store.dart';
import 'grade_terms.dart';
import 'records/intent.dart';
import 'records/guide.dart';
import 'records/reader.dart';
import 'records/catalog.dart';
import 'records/availability.dart';
import 'records/assignments.dart';
import 'business/targets.dart' show RecordTarget;

part 'records/academic.dart';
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
  }) => _read(RecordScope.selected(selection), owner, valid, deliver);

  Future<BridgeRecordState> _read(
    RecordScope selection,
    String owner,
    Future<bool> Function() valid,
    void Function(AiToolCard) deliver,
  ) async {
    final epoch = store.sessionGeneration;
    final scope = store.accountScopeSnapshot;
    final agenda = selection.kind == BridgeRecordTopic.boyaFit
        ? store.agendaService
        : null;
    final generation = agenda?.accountGeneration;
    bool current() =>
        !store.isDisposed &&
        store.sessionGeneration == epoch &&
        (agenda == null ||
            identical(agenda, store.agendaService) &&
                agenda.accountId == owner &&
                agenda.accountGeneration == generation) &&
        identical(store.activeBridgeClient, client) &&
        (client is! LiveBridgeSessionClient ||
            (client as LiveBridgeSessionClient).accountId == owner);
    Future<bool> check() async => current() && await valid() && current();
    final query = RecordRead(store, client, selection, owner, check);
    try {
      if (!await check()) return BridgeRecordState.cancelled;
      final feature = selection.feature;
      if (feature != null && !featureAudience(feature).matches(scope)) {
        query.unavailable('当前账号或校区不适用，请在功能页核对。');
      } else if (selection.page < 1 ||
          selection.filter.length > 100 ||
          selection.term.length > 64) {
        query.unavailable('请核对本机筛选条件。');
      } else {
        await query.execute();
      }
    } on RecordRevoked {
      return BridgeRecordState.cancelled;
    } on Object {
      query.unavailable('读取失败，请在对应功能页重试。');
    }
    try {
      if (!await check()) return BridgeRecordState.cancelled;
      final card = query.card();
      if (!card.unknown && selection.keys.isNotEmpty) {
        final expires =
            query.expires ??
            store.currentTimestamp().add(const Duration(minutes: 4));
        bool usable() =>
            current() && store.currentTimestamp().isBefore(expires);
        for (final entry in selection.keys.entries) {
          final index = entry.key;
          final original = card.rows[index];
          for (final element in entry.value.entries) {
            final op = element.key, key = element.value;
            Future<bool> recheck(Future<bool> Function() authorized) async {
              Future<bool> active() async =>
                  usable() && await authorized() && usable();
              if (!await active()) return false;
              final fresh = selection.fresh();
              final read = RecordRead(
                store,
                client,
                fresh,
                owner,
                active,
                force: true,
              );
              await read.execute();
              return await active() &&
                  !read.card().unknown &&
                  index < read.rows.length &&
                  read.rows[index] == original &&
                  fresh.keys[index]?[op] == key;
            }

            (selection.actions[index] ??= {})[op] = RecordTarget(
              op,
              key,
              usable,
              recheck,
            );
          }
        }
      }
      deliver(card);
      return query.state;
    } on Object {
      return BridgeRecordState.cancelled;
    }
  }
}

extension on RecordRead {
  Future<void> execute() => switch (kind) {
    BridgeRecordTopic.libraries => libraries(),
    BridgeRecordTopic.venues || BridgeRecordTopic.hangzhouVenues => venues(),
    BridgeRecordTopic.boyaFit || BridgeRecordTopic.boya => availableBoya(),
    BridgeRecordTopic.classroom || BridgeRecordTopic.courseFiles => learning(),
    BridgeRecordTopic.drive ||
    BridgeRecordTopic.driveRoots ||
    BridgeRecordTopic.driveShares ||
    BridgeRecordTopic.driveTrash => drive(),
    BridgeRecordTopic.printDocuments ||
    BridgeRecordTopic.printScans ||
    BridgeRecordTopic.printStations ||
    BridgeRecordTopic.printHistory ||
    BridgeRecordTopic.copyHistory ||
    BridgeRecordTopic.scanHistory => printing(),
    BridgeRecordTopic.evaluation || BridgeRecordTopic.signin => tasks(),
    BridgeRecordTopic.traffic || BridgeRecordTopic.networkBalance => metrics(),
    BridgeRecordTopic.overdue || BridgeRecordTopic.dueSoon => loans(),
    BridgeRecordTopic.exerciseProgress => exerciseProgress(),
    BridgeRecordTopic.loanCount || BridgeRecordTopic.cloudSpace => metrics(),
    BridgeRecordTopic.previousDetail ||
    BridgeRecordTopic.previous => throw StateError('只可在上一轮本机结果内查找'),

    BridgeRecordTopic.grades => grades(),

    BridgeRecordTopic.boyaChosen => boya(null),
    BridgeRecordTopic.boyaProgress => boya(const BykcStatisticsKey()),
    BridgeRecordTopic.course => course(),
    BridgeRecordTopic.spoc ||
    BridgeRecordTopic.judge ||
    BridgeRecordTopic.judgeAll => assignment(),
    BridgeRecordTopic.profile => profile(),
    BridgeRecordTopic.card ||
    BridgeRecordTopic.mail ||
    BridgeRecordTopic.network => metrics(),
    BridgeRecordTopic.finance => finance(),
    BridgeRecordTopic.health => health(),
    BridgeRecordTopic.loans => loans(),
    BridgeRecordTopic.ihome ||
    BridgeRecordTopic.ihomePublic ||
    BridgeRecordTopic.notices => ihome(),
    BridgeRecordTopic.seats => records(
      (page) => LibbookBookingsKey(page: page),
    ),
    BridgeRecordTopic.rooms || BridgeRecordTopic.hangzhou => records(
      (page) => CgyyOrdersKey(
        page: page - 1,
        hangzhou: kind == BridgeRecordTopic.hangzhou,
      ),
    ),
    BridgeRecordTopic.exercise => records((page) => YgdkRecordsKey(page: page)),
  };
}

String _number(num? n) =>
    n == null ? '未提供' : n.toString().replaceFirst(RegExp(r'\.0$'), '');
String _join(Iterable<String?> values) =>
    values.whereType<String>().where((v) => v.trim().isNotEmpty).join(' · ');
