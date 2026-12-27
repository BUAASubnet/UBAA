part of 'live_bridge_adapter.dart';

/// 只读预检和核对沿用原账号客户端。提交只能经 AppSessionWrites。
extension LiveBusinessReads on LiveBridgeSessionClient {
  Future<(LibraryLoan, BridgeReadMeta)> preflightLibraryLoanRenew(String id) =>
      _client.preflightLibraryLoanRenew(loanId: id);

  Future<(CgyyReservationPreflight, BridgeReadMeta)> preflightCgyyReservation(
    CgyySubmitInput input,
  ) => _client.preflightCgyyReservation(request: mapCgyySubmitRequest(input));

  Future<(LibraryLoans, BridgeReadMeta)> libraryLoansOnRoute(
    ConnectionMode route,
  ) async => bridgeRequireOnlineRead(
    await _client.libraryLoans(
      mode: route == ConnectionMode.direct
          ? BridgeReadMode.direct
          : BridgeReadMode.webVpn,
    ),
  );

  Future<(CgyyOrder, BridgeReadMeta)> cgyyOrderDetailOnRoute(
    ConnectionMode route,
    int id,
  ) async => bridgeRequireOnlineRead(
    await _client.cgyyOrderDetail(
      orderId: id,
      mode: route == ConnectionMode.direct
          ? BridgeReadMode.direct
          : BridgeReadMode.webVpn,
    ),
  );

  Future<(CgyyOrdersPage, BridgeReadMeta)> cgyyOrdersOnRoute(
    ConnectionMode route,
    CgyyOrdersKey key,
  ) => readPinnedOrders(_client, key, route);
}
