part of 'spaces_adapter.dart';

extension _Orders on _Reader {
  Future<FeatureResult> _orderPage(
    String provider,
    int page,
    String? route,
  ) async {
    if (provider == 'seat') return load(LibbookBookingsKey(page: page), route);
    final key = CgyyOrdersKey(page: page - 1, hangzhou: provider == 'hangzhou');
    final live = client;
    if (route == null || live is! LiveBridgeSessionClient) {
      return load(key, route);
    }
    final mode = ConnectionMode.values.byName(route);
    if (!await valid()) throw const FormatException('预约账号已变化');
    final result = await live.cgyyOrdersOnRoute(toConnectionMode(mode), key);
    if (result.pinnedRoute != toConnectionMode(mode) || !await valid()) {
      throw const FormatException('预约路线已变化');
    }
    return key.hangzhou
        ? bridgeMapHangzhouCgyyOrdersResult(result.data, mode)
        : bridgeMapCgyyOrdersResult(result.data, mode);
  }

  Future<List<_Candidate>> orders(String provider, String? route) async {
    final rows = <_Candidate>[];
    for (var page = 1; ; page++) {
      final data = await _orderPage(provider, page, route);
      final paging = data.pagination;
      if (paging != null && paging.page != page) {
        throw const FormatException('预约页码不匹配');
      }
      route ??= data.resolvedRoute!.name;
      for (final detail in data.details) {
        final item = _booking(detail, provider, route, page);
        if (item == null) {
          missing.add(provider);
          continue;
        }
        rows.add(item);
      }
      if (paging == null ||
          !(paging.hasMore ?? page < paging.effectiveTotalPages)) {
        break;
      }
    }
    return rows;
  }

  Future<_Candidate> order(BridgeAgentSpace row, String id) async {
    if (row.provider == 'beijing') {
      final live = client;
      final mode = ConnectionMode.values.byName(row.route);
      final number = int.parse(id);
      final FeatureResult data;
      if (live is LiveBridgeSessionClient) {
        if (!await valid()) throw const FormatException('操作已取消');
        final result = await live.cgyyOrderDetailOnRoute(
          toConnectionMode(mode),
          number,
        );
        if (result.pinnedRoute != toConnectionMode(mode) || !await valid()) {
          throw const FormatException('预约路线已变化');
        }
        data = bridgeMapCgyyOrderDetailResult(result.data, mode);
      } else {
        data = await load(CgyyOrderDetailKey(number), row.route);
      }
      final detail = data.details.singleOrNull;
      final item = detail == null
          ? null
          : _booking(detail, row.provider, row.route, row.page ?? 1);
      if (item == null || item.row.id != id) {
        throw const FormatException('订单详情不匹配');
      }
      return item;
    }
    final result = (await orders(
      row.provider,
      row.route,
    )).where((item) => item.row.id == id).singleOrNull;
    if (result == null) throw const FormatException('未找到原预约');
    return result;
  }

  Future<BridgeAgentReply> check(
    BridgeAgentSpace row,
    bool cancel,
    String? orderId, {
    bool accepted = false,
    bool submitted = false,
  }) async {
    final kind = submitted
        ? BridgeAgentReplyKind.submitted
        : BridgeAgentReplyKind.read;
    final unknown = BridgeAgentReply(kind: kind, outcome: _unknown);
    if (cancel) orderId = row.id;
    if (orderId == null) {
      final items = await orders(row.provider, row.route);
      if (missing.isNotEmpty) return unknown;
      orderId = matchingOrder(
        target: row,
        rows: [for (final item in items) item.row],
      );
    }
    if (orderId == null) return unknown;
    final item = await order(row, orderId);
    final action = item.action;
    final booking = item.booking;
    return BridgeAgentReply(
      kind: kind,
      orderCheck: BridgeOrderCheck(
        target: row,
        actual: item.row,
        orderId: orderId,
        cancel: cancel,
        accepted: accepted,
        state: action is CgyyCancelAction
            ? BridgeCgyyOrderState.values.byName(action.state.name)
            : null,
        cancelled:
            action is CgyyCancelAction &&
            action.confirmsCancellationOf(int.parse(orderId)),
        orderStatus: booking is CgyyOrderRecord ? booking.orderStatus : null,
        checkStatus: booking is CgyyOrderRecord ? booking.checkStatus : null,
        seatEligibility:
            action is LibbookCancelAction && action.bookingId == orderId
            ? BridgeActionEligibility.values.byName(action.eligibility.name)
            : null,
      ),
    );
  }
}

_Candidate? _booking(
  FeatureDetail detail,
  String provider,
  String route,
  int page,
) {
  final item = detail.space;
  if (item is LibbookBookingRecord && provider == 'seat') {
    final start = _stamp(item.day, item.beginTime),
        end = _stamp(item.day, item.endTime);
    if (start == null || end == null || item.id.isEmpty) return null;
    final action = detail.action<LibbookCancelAction>();
    final eligible =
        action != null &&
        action.bookingId == item.id &&
        action.page == page &&
        action.limit > 0 &&
        action.eligibility == ActionEligibility.allowed;
    return (
      row: BridgeAgentSpace(
        provider: provider,
        id: item.id,
        title: item.seatNumber,
        campus: _libraryCampus(item.name),
        building: businessLabel([item.name, item.areaName]),
        start: start,
        end: end,
        route: route,
        eligible: eligible,
        status: item.statusName,
        page: page,
      ),
      action: action,
      booking: item,
    );
  }
  if (item is! CgyyOrderRecord || item.id <= 0) return null;
  final start = _stamp(item.reservationDate, item.reservationStartDate),
      end = _stamp(item.reservationDate, item.reservationEndDate);
  if (start == null || end == null) return null;
  final hz = provider == 'hangzhou';
  final local = detail.action<CgyyCancelAction>();
  final remote = detail.action<HangzhouCgyyCancelAction>();
  final eligible = hz
      ? remote != null && remote.isUsable && remote.orderId == item.id
      : local != null && local.hasCanonicalTarget && local.orderId == item.id;
  if (!hz && local != null && local.orderId != item.id) return null;
  final row = BridgeAgentSpace(
    provider: provider,
    id: '${item.id}',
    site: item.venueSiteId?.toString(),
    title: businessLabel([item.siteName, item.venueSpaceName]),
    campus: item.campusName ?? '',
    building: item.venueName ?? '',
    start: start,
    end: end,
    route: route,
    eligible: eligible,
    status: item.statusText,
    page: page,
  );
  return (row: row, action: hz ? remote : local, booking: item);
}
