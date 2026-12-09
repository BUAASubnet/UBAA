import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../support/mapping.dart';
import 'projection.dart';

Future<FeatureResult> bridgeFetchHomeSpoc(
  BridgeClient client,
  String accountId,
) async {
  final scan = await client.scanSpoc();
  if (!scan.complete &&
      scan.selectedTerm != null &&
      scan.selectedTerm != scan.data.termCode) {
    final cached = await client.readHomeSpocCached();
    if (cached != null &&
        cached.complete &&
        cached.data.termCode == scan.selectedTerm) {
      final route = bridgeToConnectionMode(cached.sourceRoute);
      final result = bridgeMapSpocHome(cached.data, route);
      return FeatureResult.partial(
        error: _partialScan,
        summary: result.summary,
        details: result.details,
        overview: result.overview,
        resolvedRoute: route,
        evidence: DataEvidence(
          origin: DataOrigin.persisted,
          accountId: accountId,
          complete: true,
          savedForOffline: true,
          fetchedAt: bridgeCacheTime(cached.fetchedAt.toInt()),
        ),
      );
    }
  }
  final result = bridgeOnlineRead(
    bridgeMapSpocHome(
      scan.data,
      bridgeToConnectionMode(scan.route.resolvedRoute),
    ),
    complete: scan.complete,
    accountId: accountId,
  );
  if (scan.complete) return result;
  return FeatureResult.partial(
    error: result.error ?? _partialScan,
    summary: result.summary,
    details: result.details,
    overview: result.overview,
    resolvedRoute: result.resolvedRoute,
    evidence: result.evidence,
  );
}

const _partialScan = UiError(
  code: UbaaErrorCode.upstreamUnavailable,
  title: '作业读取不完整',
  message: '部分课程作业未能读取，请刷新后重试。',
  retryable: true,
);
