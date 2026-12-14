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

  Future<BridgeWriteOutcome> check(
    BridgeAgentSpace row,
    bool cancel,
    String? orderId, {
    bool accepted = false,
  }) async {
    if (cancel) orderId = row.id;
    if (orderId == null) {
      final items = await orders(row.provider, row.route);
      if (missing.isNotEmpty) return _unknown;
      orderId = items
          .where((item) => _sameSlot(item.row, row) && item.row.eligible)
          .singleOrNull
          ?.row
          .id;
    }
    if (orderId == null) return _unknown;
    final item = await order(row, orderId);
    if (!_sameSlot(item.row, row)) return _unknown;
    final state = _state(item, cancel, accepted);
    return BridgeWriteOutcome(
      kind: state,
      campusReceipt:
          state == BridgeWriteOutcomeKind.verified ||
              state == BridgeWriteOutcomeKind.pendingApproval
          ? BridgeCampusReceipt(id: orderId, start: row.start, end: row.end)
          : null,
    );
  }
}

bool _sameSlot(BridgeAgentSpace actual, BridgeAgentSpace target) =>
    actual.provider == target.provider &&
    actual.route == target.route &&
    actual.start == target.start &&
    actual.end == target.end &&
    actual.title == target.title &&
    actual.building == target.building &&
    (actual.provider == 'seat' || actual.site == target.site);

BridgeWriteOutcomeKind _state(_Candidate item, bool cancel, bool accepted) {
  final action = item.action;
  if (action is CgyyCancelAction) {
    if (cancel) {
      return action.confirmsCancellationOf(int.parse(item.row.id))
          ? BridgeWriteOutcomeKind.verified
          : BridgeWriteOutcomeKind.unknown;
    }
    return switch (action.state) {
      CgyyOrderState.established => BridgeWriteOutcomeKind.verified,
      CgyyOrderState.pending => BridgeWriteOutcomeKind.pendingApproval,
      CgyyOrderState.rejected ||
      CgyyOrderState.cancelled => BridgeWriteOutcomeKind.rejected,
      CgyyOrderState.unknown => BridgeWriteOutcomeKind.unknown,
    };
  }
  if (item.row.provider == 'seat') {
    if (cancel) {
      return accepted &&
              action is LibbookCancelAction &&
              action.bookingId == item.row.id &&
              action.eligibility == ActionEligibility.denied
          ? BridgeWriteOutcomeKind.verified
          : BridgeWriteOutcomeKind.unknown;
    }
    return item.row.eligible
        ? BridgeWriteOutcomeKind.verified
        : BridgeWriteOutcomeKind.unknown;
  }
  final booking = item.booking;
  if (item.row.provider != 'hangzhou' || booking is! CgyyOrderPresentation) {
    return BridgeWriteOutcomeKind.unknown;
  }
  if (cancel) {
    return booking.orderStatus == 2
        ? BridgeWriteOutcomeKind.verified
        : BridgeWriteOutcomeKind.unknown;
  }
  return switch ((booking.orderStatus, booking.checkStatus ?? 0)) {
    (2, _) || (_, < 0) => BridgeWriteOutcomeKind.rejected,
    (1, 1) => BridgeWriteOutcomeKind.verified,
    (1, > 1) => BridgeWriteOutcomeKind.pendingApproval,
    _ => BridgeWriteOutcomeKind.unknown,
  };
}

_Candidate? _booking(
  FeatureDetail detail,
  String provider,
  String route,
  int page,
) {
  final item = detail.presentation;
  if (item is LibbookBookingPresentation && provider == 'seat') {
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
  if (item is! CgyyOrderPresentation || item.id <= 0) return null;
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
