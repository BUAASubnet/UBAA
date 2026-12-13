part of '../../task_business.dart';

bool _localRead(BridgeTaskRead r) =>
    r.kind == BridgeTaskReadKind.loans || r.kind == BridgeTaskReadKind.venues;

extension on TaskBusiness {
  Future<List<BridgeTaskReadResult>> _batch(
    List<BridgeTaskRead> requests,
    BusinessCurrent current,
    Future<void> Function() readCalendar,
    List<_Venue> venues,
  ) async {
    if (!await current()) throw const AiException('任务已停止');
    final results = await Future.wait<BridgeTaskReadResult?>([
      if (requests.any((r) => !_localRead(r)))
        readCalendar().then<BridgeTaskReadResult?>((_) => null),
      for (final request in requests.where(_localRead))
        _read(request, current, venues),
    ]);
    return results.whereType<BridgeTaskReadResult>().toList();
  }

  Future<BridgeTaskReadResult> _read(
    BridgeTaskRead request,
    BusinessCurrent current,
    List<_Venue> venues,
  ) async {
    try {
      if (request.kind == BridgeTaskReadKind.venues) {
        return await _readVenues(request, current, venues);
      }
      final client = _client;
      final value = await client.fetchDynamicSlot(
        const LibraryLoansKey(),
        forceRefresh: true,
      );
      if (value is! OnlineLibraryLoans ||
          value.evidence.accountId != client.accountId) {
        return _unavailable(request);
      }
      final route = value.source.route.resolvedRoute;
      if (route != BridgeConnectionMode.direct) {
        return _unavailable(request, unsupported: true, route: route);
      }
      return BridgeTaskReadResult(
        id: request.id,
        resolvedRoute: route,
        fetchedAtMs: value.evidence.fetchedAt.millisecondsSinceEpoch,
        coverage: value.evidence.complete
            ? BridgeTaskCoverage.complete
            : BridgeTaskCoverage.partial,
        loans: value.source.data,
        venues: const [],
      );
    } on BackendException catch (e) {
      if (_authentication(e) || e.accountMismatch || e.clientDisposed) rethrow;
      final route = e.resolvedRoute;
      return _unavailable(
        request,
        route: route == null ? null : toConnectionMode(route),
        unsupported:
            e.code == UbaaErrorCode.unsupported ||
            request.kind == BridgeTaskReadKind.loans &&
                (route == ConnectionMode.webvpn ||
                    e.diagnostic?.reason == 'campus_network_required'),
      );
    }
  }
}

BridgeTaskReadResult _unavailable(
  BridgeTaskRead request, {
  bool unsupported = false,
  BridgeConnectionMode? route,
}) => BridgeTaskReadResult(
  id: request.id,
  coverage: unsupported
      ? BridgeTaskCoverage.unsupported
      : BridgeTaskCoverage.failed,
  resolvedRoute: route,
  venues: const [],
);

// 历史卡仅显示图书馆给出的校园日期，不做设备时区转换。
String? _displayDueDay(String? value) {
  if (value == null ||
      !RegExp(
        r'^\d{4}-\d{2}-\d{2}(?: (?:[01]\d|2[0-3]):[0-5]\d:[0-5]\d)?$',
      ).hasMatch(value)) {
    return null;
  }
  return homeParseDate(value) == null ? null : value.substring(0, 10);
}
