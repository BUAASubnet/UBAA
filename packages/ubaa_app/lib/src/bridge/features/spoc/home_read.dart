import 'package:ubaa_bindings/ubaa_bindings.dart' hide SpocSubmitAction;
import 'package:ubaa_app/domain.dart';

import '../../support/mapping.dart';

Future<ReadResult<SpocAssignments>> bridgeFetchHomeSpoc(
  BridgeClient client,
  String accountId,
) async {
  final (data, meta) = bridgeRequireOnlineRead(
    await client.spocAssignments(mode: BridgeReadMode.auto),
  );
  if (!meta.complete) {
    final cached = await client.spocAssignments(mode: BridgeReadMode.cached);
    if (cached != null) {
      final (cachedData, cachedMeta) = cached;
      if (cachedMeta.complete && cachedData.termCode == data.termCode) {
        return ReadResult<SpocAssignments>(
          data: cachedData,
          partialError: _partialScan,
          resolvedRoute: cachedMeta.route,
          evidence: DataEvidence(
            origin: DataOrigin.persisted,
            accountId: accountId,
            complete: true,
            savedForOffline: true,
            fetchedAt: bridgeCacheTime(cachedMeta.fetchedAt ?? 0),
          ),
        );
      }
    }
  }
  return ReadResult<SpocAssignments>(
    data: data,
    resolvedRoute: meta.route,
    evidence: DataEvidence(
      accountId: accountId,
      origin: DataOrigin.online,
      fetchedAt: DateTime.now(),
      complete: meta.complete,
      savedForOffline: false,
    ),
    partialError: meta.complete ? null : _partialScan,
  );
}

const _partialScan = UiError(
  code: UbaaErrorCode.upstreamUnavailable,
  title: '作业读取不完整',
  message: '部分课程作业未能读取，请刷新后重试。',
  retryable: true,
);
