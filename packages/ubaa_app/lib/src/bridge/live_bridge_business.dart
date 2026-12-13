part of 'live_bridge_adapter.dart';

/// 只读预检和核对沿用原账号客户端。提交只能经 AppSessionWrites。
extension LiveBusinessReads on LiveBridgeSessionClient {
  Future<BridgeLibraryLoanPreflight> preflightLibraryLoanRenew(String id) =>
      _client.preflightLibraryLoanRenew(loanId: id);

  Future<BridgeCgyyReservationPreflight> preflightCgyyReservation(
    CgyySubmitInput input,
  ) => _client.preflightCgyyReservation(request: mapCgyySubmitRequest(input));

  Future<BridgeCallerPinnedLibraryLoans> libraryLoansOnRoute(
    BridgeConnectionMode route,
  ) => _client.libraryLoansOnRoute(route: route);

  Future<BridgeCallerPinnedCgyyOrder> cgyyOrderDetailOnRoute(
    BridgeConnectionMode route,
    int id,
  ) => _client.cgyyOrderDetailOnRoute(route: route, id: id);

  Future<BridgeCallerPinnedCgyyOrders> cgyyOrdersOnRoute(
    BridgeConnectionMode route,
    CgyyOrdersKey key,
  ) => readPinnedOrders(_client, key, route);
}
