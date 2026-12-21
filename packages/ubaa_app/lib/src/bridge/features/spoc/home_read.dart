import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';

import '../../support/mapping.dart';
import 'projection.dart';

Future<FeatureResult> bridgeFetchHomeSpoc(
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
        final result = bridgeMapSpocHome(cachedData, cachedMeta.route);
        return FeatureResult.partial(
          error: _partialScan,
          summary: result.summary,
          details: result.details,
          overview: result.overview,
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
  return bridgeOnlineRead(
    bridgeMapSpocHome(data, meta.route),
    complete: meta.complete,
    accountId: accountId,
  );
}

const _partialScan = UiError(
  code: UbaaErrorCode.upstreamUnavailable,
  title: '作业读取不完整',
  message: '部分课程作业未能读取，请刷新后重试。',
  retryable: true,
);
