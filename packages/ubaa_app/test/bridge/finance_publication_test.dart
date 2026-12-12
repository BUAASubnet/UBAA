import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

final class _Finance extends Fake implements BridgeClient {
  _Finance(this.stored, this.failure);
  final bool stored;
  final BridgeCacheFailure? failure;

  @override
  Future<BridgeFinanceResult> financeIncomes() async => BridgeFinanceResult(
    data: const BridgeFinanceIncomes(entries: [], total: 0),
    route: const BridgeRouteDecision(
      initialRoute: BridgeConnectionMode.direct,
      resolvedRoute: BridgeConnectionMode.direct,
      network: BridgeNetworkState.campus,
      usedFallback: false,
    ),
    savedForOffline: stored,
    saveError: failure,
  );
}

void main() {
  for (final (stored, failure) in [
    (true, null),
    (false, null),
    (false, BridgeCacheFailure.capacity),
    (false, BridgeCacheFailure.superseded),
  ]) {
    test('财务在线结果沿用本次缓存回执：保存=$stored，故障=$failure', () async {
      final client = LiveBridgeSessionClient(
        _Finance(stored, failure),
        configDir: 'fixture',
      );
      final result = await client.fetchFinanceIncomes();
      expect(result.fromCache, isFalse);
      expect(result.savedForOffline, stored);
      expect(result.saveError, failure?.name);
    });
  }
}
