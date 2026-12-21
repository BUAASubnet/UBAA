import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';

import 'projection.dart';

FeatureResult bridgeTodayResult(
  List<TodayClass> items, {
  required DataEvidence evidence,
  ConnectionMode? route,
}) {
  final details = [for (final item in items) bridgeTodayDetail(item)];
  if (!evidence.complete) {
    return FeatureResult.partial(
      error: const UiError(
        code: UbaaErrorCode.upstreamUnavailable,
        title: '课表不完整',
        message: '今日课表只读取到部分数据。',
        retryable: true,
      ),
      details: details,
      evidence: evidence,
      resolvedRoute: route,
    );
  }
  return details.isEmpty
      ? FeatureResult.empty(evidence: evidence, resolvedRoute: route)
      : FeatureResult.success(
          summary: '${details.length}门今日课程',
          details: details,
          evidence: evidence,
          resolvedRoute: route,
        );
}
