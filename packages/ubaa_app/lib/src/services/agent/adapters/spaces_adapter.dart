import 'package:clock/clock.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import '../../../bridge/agenda/models.dart' show toConnectionMode;
import '../../../bridge/bridge_adapter.dart';
import '../../../bridge/bridge_exceptions.dart';
import '../../../bridge/features/cgyy/projection.dart';
import '../../../bridge/live_bridge_adapter.dart';
import '../../../session/app_session_writes.dart';
import '../../../store/resource_keys.dart';
import '../../../store/resource_store.dart';
import '../../../write/cgyy_validation.dart';
import '../../business/period.dart';
import '../../business/targets.dart';
import '../host_resources.dart';
import 'read_error.dart';

part 'space_catalog.dart';
part 'space_orders.dart';

typedef _Candidate = ({
  BridgeAgentSpace row,
  FeatureAction? action,
  SpaceRecord? booking,
});
typedef _Form = ({
  BridgeCampusRequest request,
  Future<ActionResult> Function() send,
});
typedef _Valid = Future<bool> Function();
const _unknown = BridgeWriteOutcome(kind: BridgeWriteOutcomeKind.unknown);
const _rejected = BridgeWriteOutcome(kind: BridgeWriteOutcomeKind.rejected);

final class AgentSpacesAdapter {
  AgentSpacesAdapter(this.store, this.writes, this.ui);
  final ResourceStore store;
  BridgeSessionClient get client =>
      store.activeBridgeClient ?? (throw const FormatException('会话已结束'));
  final AppSessionWrites writes;
  AiBusinessInteraction ui;

  Future<BridgeAgentReply> call(
    BridgeAgentHostCall call,
    AgentHostResourceStore resources,
    Future<bool> Function() valid,
  ) async {
    final request = call.campusRequest!;
    final reader = _Reader(store, client, valid);
    switch (call.kind) {
      case BridgeAgentHostKind.read:
        if (request.kind == BridgeCampusOperation.checkSpace) {
          return reader.check(request.space!, request.cancel!, request.order);
        }
        final rows = request.filter != null
            ? await reader.search(request.filter!)
            : [
                await reader.reload(
                  request.space!,
                  request.kind == BridgeCampusOperation.bookingDetail,
                ),
              ];
        return BridgeAgentReply(
          kind: BridgeAgentReplyKind.read,
          spaces: BridgeAgentSpaces(
            rooms: reader.rooms,
            items: rows.map((item) => item.row).toList(),
            missingSources: reader.missing.toList(),
          ),
        );
      case BridgeAgentHostKind.prepare:
        return _prepare(reader, request, resources);
      case BridgeAgentHostKind.submit:
        final form = resources.take<_Form>(call.hostResourceToken ?? '');
        if (call.submitToken == null ||
            form == null ||
            form.request != request ||
            !await valid()) {
          return _submitted(_rejected);
        }
        return _submit(reader, form);
    }
  }

  Future<BridgeAgentReply> _prepare(
    _Reader reader,
    BridgeCampusRequest request,
    AgentHostResourceStore resources,
  ) async {
    const changed = BridgeAgentReply(
      kind: BridgeAgentReplyKind.prepared,
      error: BridgeAgentHostError.staleRef,
    );
    final row = request.space!;
    final cancel = request.kind == BridgeCampusOperation.cancel;
    if (!cancel && request.kind != BridgeCampusOperation.reserve) {
      return changed;
    }
    final current = await reader.reload(row, cancel);
    if (!row.eligible ||
        current.row != row ||
        current.action == null ||
        !await reader.valid()) {
      return changed;
    }
    final label = businessLabel([
      row.campus,
      row.building,
      row.title,
      row.start,
      row.end,
    ]);
    final send = await _form(current.action!, row, label, reader.valid);
    if (send == null || !await reader.valid()) return changed;
    final _Form form = (request: request, send: send);
    return BridgeAgentReply(
      kind: BridgeAgentReplyKind.prepared,
      campusPrepared: BridgeCampusPrepared(
        request: request,
        hostResourceToken: resources.put(form),
        confirmation: BridgeAgentConfirmation(
          target: label,
          conflicts: const [],
          consequence: cancel ? '取消这笔预约，原时段可能无法恢复' : '提交该时段的预约，需以学校审核结果为准',
        ),
      ),
    );
  }

  Future<Future<ActionResult> Function()?> _form(
    FeatureAction action,
    BridgeAgentSpace row,
    String label,
    _Valid valid,
  ) async {
    if (action is LibbookReserveAction) {
      return () => writes.libbookReserve(action);
    }
    if (action is LibbookCancelAction) {
      return () => writes.libbookCancelBooking(action);
    }
    if (action is CgyyCancelAction) return () => writes.cgyyCancelOrder(action);
    if (action is HangzhouCgyyCancelAction) {
      final reason = await ui.reason?.call();
      if (reason == null || reason.trim().isEmpty) return null;
      return () => writes.hangzhouCgyyCancelOrder(action, reason: reason);
    }
    if (action is! CgyyReserveAction) return null;
    final actions = List<CgyyReserveAction>.unmodifiable([action]);
    if (row.provider == 'hangzhou') {
      final input = await ui.hangzhou?.call((
        actions: actions,
        label: label,
        captcha: () async {
          if (!await valid()) throw const FormatException('操作已取消');
          return writes.hangzhouCgyyCaptcha();
        },
      ));
      if (input == null || !identical(input.actions.singleOrNull, action)) {
        return null;
      }
      final checked = validateHangzhouCgyySubmitInput(input);
      return () => writes.hangzhouCgyySubmitReservation(checked);
    }
    final route = ConnectionMode.values.byName(row.route);
    final input = await ui.venue?.call((
      actions: actions,
      route: route,
      label: label,
      purposes: (refresh) async {
        if (!await valid()) throw const FormatException('操作已取消');
        return writes.fetchCgyyPurposes(forceRefresh: refresh);
      },
    ));
    if (input == null ||
        !identical(input.actions.singleOrNull, action) ||
        !await valid()) {
      return null;
    }
    final checked = validateCgyySubmitInput(input);
    final live = client;
    if (live is LiveBridgeSessionClient) {
      final result = await live.preflightCgyyReservation(checked);
      final target = result.targets.singleOrNull;
      if (result.route.resolvedRoute != toConnectionMode(route) ||
          result.venueSiteId != action.venueSiteId ||
          result.reservationDate != action.reservationDate ||
          target == null ||
          target.spaceId != action.spaceId ||
          target.timeId != action.timeId ||
          target.timeOrdinal != action.timeOrdinal ||
          target.venueSpaceGroupId != action.venueSpaceGroupId) {
        return null;
      }
    }
    return () => writes.cgyySubmitReservation(checked, expectedRoute: route);
  }

  BridgeAgentReply _submitted(BridgeWriteOutcome outcome) =>
      BridgeAgentReply(kind: BridgeAgentReplyKind.submitted, outcome: outcome);

  Future<BridgeAgentReply> _submit(_Reader reader, _Form form) async {
    final row = form.request.space!;
    final cancel = form.request.kind == BridgeCampusOperation.cancel;
    final ActionResult result;
    try {
      result = await form.send();
    } on BackendException catch (error) {
      return _submitted(
        error.code == UbaaErrorCode.businessRejected ? _rejected : _unknown,
      );
    }
    if (result.issue?.code == UbaaErrorCode.businessRejected)
      return _submitted(_rejected);
    if (result.resolvedRoute?.name != row.route || !await reader.valid()) {
      return _submitted(_unknown);
    }
    final order =
        result.cgyyReceipt?.orderId ?? result.hangzhouReceipt?.orderId;
    if (!cancel && row.provider != 'seat' && (order == null || order <= 0)) {
      return _submitted(_unknown);
    }
    return reader.check(
      row,
      cancel,
      order?.toString(),
      accepted: result.success,
      submitted: true,
    );
  }
}

final class _Reader {
  _Reader(this.store, this.client, this.valid);
  final ResourceStore store;
  final rooms = <BridgeRoomAvailability>[];
  final BridgeSessionClient client;
  final _Valid valid;
  final missing = <String>{};
  Future<FeatureResult> load(DynamicResourceKey key, [String? route]) async {
    if (!await valid()) throw const FormatException('操作已取消');
    final slot = store.dynamicSlot<FeatureResult>(key);
    await store.refreshDynamicSlot<FeatureResult>(key, forceRefresh: true);
    final result = slot.value.data;
    if (!await valid()) throw const FormatException('操作已取消');
    if (slot.value.issue case final issue?) throw issue;
    if (result?.error case final error?) throw error;
    if (result == null ||
        result.resolvedRoute == null ||
        route != null && route != result.resolvedRoute!.name ||
        result.evidence?.complete == false ||
        result.evidence != null &&
            result.evidence!.origin != DataOrigin.online) {
      throw const FormatException('无法核实当前预约数据');
    }
    return result;
  }

  Future<_Candidate> reload(BridgeAgentSpace row, bool booking) async {
    if (booking) return order(row, row.id);
    final filter = BridgeSpaceQuery(
      scope: row.provider == 'seat'
          ? BridgeSpaceScope.librarySeats
          : BridgeSpaceScope.venues,
      date: row.start.substring(0, 10),
      building: row.building,
    );
    final items = row.provider == 'seat'
        ? await seats(filter, row)
        : await venues(filter, row.provider == 'hangzhou', row);
    final current = items
        .where((candidate) => candidate.row == row)
        .singleOrNull;
    if (current == null) throw const FormatException('场次或资格已变化');
    return current;
  }
}

String? _stamp(String? date, String? time) {
  final day = businessDate(date ?? time);
  final minute = businessMinute(time);
  if (day == null ||
      minute == null ||
      time!.contains('-') && businessDate(time) != day) {
    return null;
  }
  return '${day}T${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}:00';
}
