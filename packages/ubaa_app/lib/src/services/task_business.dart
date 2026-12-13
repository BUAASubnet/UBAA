import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../bridge/agenda/models.dart';
import '../bridge/bridge_exceptions.dart';
import '../bridge/features/cgyy/projection.dart';
import '../bridge/live_bridge_adapter.dart';
import '../bridge/live_bridge_dynamic_reads.dart';
import '../bridge/support/mapping.dart' show bridgeMapError;
import '../store/resource_keys.dart';
import '../store/resource_store.dart';
import '../write/cgyy_validation.dart';
import 'assistant_business.dart';
import 'assistant_campus.dart';
import 'assistant_schedule.dart' show scheduleExpired;
import 'business/job.dart' show BusinessCurrent, businessMinute, businessDate;
import 'business/targets.dart';

part 'task/business/agenda.dart';
part 'task/business/reads.dart';
part 'task/business/review.dart';
part 'task/business/school.dart';
part 'task/business/venues.dart';

const _interrupted = BridgeTaskReply(
  kind: BridgeTaskReplyKind.interrupted,
  reads: [],
);
const _unknownCheck = BridgeTaskReply(
  kind: BridgeTaskReplyKind.check,
  reads: [],
  check: BridgeTaskCheck(),
);

/// 仅在本轮保存表单和复查对象。调度器持有票据，Rust 判定下一步。
final class TaskBusiness {
  TaskBusiness({
    required this.business,
    required this.resources,
    required this.tools,
  }) : _generation = resources?.sessionGeneration;

  final AssistantBusiness? business;
  final ResourceStore? resources;
  final AiTurnTools? tools;
  final int? _generation;
  final _venues = <_Venue>[];
  AiBusinessInteraction? _dialog;
  _Reviewed? _reviewed;
  ({int id, ConnectionMode route, String date})? _checkedOrder;

  void dismiss() {
    final dialog = _dialog;
    _dialog = null;
    _reviewed = null;
    _venues.clear();
    _checkedOrder = null;
    dialog?.dismiss?.call();
  }

  LiveBridgeSessionClient get _client {
    final client = business?.client;
    if (client is! LiveBridgeSessionClient || client.accountId == null) {
      throw const AiException('当前账号未绑定');
    }
    return client;
  }

  Future<bool> _valid(BusinessCurrent current) async {
    final store = resources;
    return await current() &&
        (store == null ||
            !store.isDisposed &&
                store.sessionGeneration == _generation &&
                (business == null ||
                    identical(store.activeBridgeClient, business!.client)));
  }

  /// 历史只复用查询条件，不恢复原任务、表单和可办理引用。
  Future<BridgeTaskCard> refreshHistory(
    BridgeTaskRead query, {
    required BusinessCurrent current,
  }) async {
    if (!_localRead(query)) throw const AiException('该卡片不是借阅或场地查询');
    Future<bool> valid() => _valid(current);
    if (!await valid()) throw const AiException('刷新已取消');
    final result = await _read(query, valid, []);
    if (!await valid()) throw const AiException('刷新已取消');
    return BridgeTaskCard(
      queryId: result.id,
      kind: query.kind,
      resolvedRoute: result.resolvedRoute,
      coverage: result.coverage,
      fetchedAtMs: result.fetchedAtMs,
      sources: const [],
      rows: [
        for (final loan in result.loans?.entries ?? const <BridgeLibraryLoan>[])
          BridgeTaskRow(
            title: loan.title,
            date: _displayDueDay(loan.dueDate),
            remaining: loan.canRenewTimes,
            notArranged: false,
          ),
        for (final venue in result.venues)
          BridgeTaskRow(
            title: venue.levels.join(' · '),
            start: venue.start,
            end: venue.end,
            available: venue.available,
            restriction: venue.restriction,
            notArranged: false,
          ),
      ],
    );
  }

  Future<BridgeTaskReply> respond(
    BridgeTaskNeed need, {
    required BusinessCurrent current,
    required Future<void> Function() readCalendar,
  }) async {
    Future<bool> valid() => _valid(current);
    try {
      if (!await valid()) return _interrupted;
      final reply = switch (need.kind) {
        BridgeTaskNeedKind.reads => BridgeTaskReply(
          kind: BridgeTaskReplyKind.reads,
          reads: await _batch(need.reads, valid, readCalendar, _venues),
        ),
        BridgeTaskNeedKind.review => await _review(need, valid, readCalendar),
        BridgeTaskNeedKind.submit => await _submit(need, valid),
        BridgeTaskNeedKind.check => await _check(need.action!, valid),
        BridgeTaskNeedKind.overview ||
        BridgeTaskNeedKind.classrooms ||
        BridgeTaskNeedKind.study ||
        BridgeTaskNeedKind.schedule ||
        BridgeTaskNeedKind.business ||
        BridgeTaskNeedKind.records ||
        BridgeTaskNeedKind.guide ||
        BridgeTaskNeedKind.memory ||
        BridgeTaskNeedKind.selection ||
        BridgeTaskNeedKind.confirmation ||
        BridgeTaskNeedKind.authentication ||
        BridgeTaskNeedKind.permission => _interrupted,
      };
      return await valid() ? reply : _interrupted;
    } on Object catch (error) {
      if (need.kind == BridgeTaskNeedKind.submit || !await valid()) {
        return _interrupted;
      }
      final failure = error is BridgeError ? bridgeMapError(error) : error;
      if (failure is BackendException && _authentication(failure)) {
        return const BridgeTaskReply(
          kind: BridgeTaskReplyKind.authenticate,
          reads: [],
        );
      }
      if (need.kind == BridgeTaskNeedKind.check) return _unknownCheck;
      if (need.kind == BridgeTaskNeedKind.review &&
          (failure is BackendException || failure is AgendaException)) {
        return _changed;
      }
      return _interrupted;
    }
  }
}

bool _authentication(BackendException e) =>
    !e.accountMismatch &&
    (e.code == UbaaErrorCode.authenticationRequired || e.captchaRequired);
