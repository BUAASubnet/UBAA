import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/live_bridge_mappers.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('mapBridgeCampusMetrics 将未缓存的空项映射为 null 而非读取失败', () {
    const emptyAmount = BridgeCampusAmountMetric(
      value: null,
      failure: null,
      fetchedAt: 0,
    );
    const emptyCount = BridgeCampusCountMetric(
      value: null,
      failure: null,
      fetchedAt: 0,
    );
    final metrics = mapBridgeCampusMetrics(
      BridgeCampusMetrics(
        networkBalance: emptyAmount,
        cardBalance: emptyAmount,
        unreadMail: emptyCount,
        borrowedBooks: emptyCount,
        cloudStorageRemaining: BridgeCampusAmountMetric(
          value: null,
          failure: BridgeCampusMetricFailure(
            code: BridgeErrorCode.upstreamUnavailable,
            message: '上游暂时不可用',
          ),
          fetchedAt: 1700000000,
        ),
      ),
    );

    expect(metrics.networkBalance, isNull);
    expect(metrics.cardBalance, isNull);
    expect(metrics.unreadMail, isNull);
    expect(metrics.borrowedBooks, isNull);
    expect(
      metrics.cloudStorageRemaining,
      isA<CampusMetricFailure<CampusAmount>>(),
    );
    final failure =
        metrics.cloudStorageRemaining! as CampusMetricFailure<CampusAmount>;
    expect(failure.message, '上游暂时不可用');
    expect(failure.error?.code, UbaaErrorCode.upstreamUnavailable);
  });
}
