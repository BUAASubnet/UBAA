import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import 'synthetic_bridge.dart';

final class _CampusBackend extends SyntheticBridgeBackend {
  @override
  Future<FeatureResult> loadFeatureQuery(
    FeatureId feature,
    FeatureQuery query,
  ) => throw StateError('资料和流量不走通用功能查询');
}

void main() {
  for (final id in [CoreSlotId.portalIdentity, CoreSlotId.networkUsage]) {
    test('合成 $id 本地未命中时不返回在线数据', () async {
      final client = await _CampusBackend().open(configDir: 'fixture');
      addTearDown(client.dispose);
      expect(await client.readLocalCoreSlot(id), isNull);
      expect(
        await client.fetchCoreSlot(id, forceRefresh: true),
        id == CoreSlotId.portalIdentity
            ? isA<PortalIdentity>()
            : isA<NetworkUsage>(),
      );
    });

    test('合成 $id 已取消的刷新不返回数据', () async {
      final client = await _CampusBackend().open(configDir: 'fixture');
      addTearDown(client.dispose);
      final cancellation = RequestCancellation()..cancel();
      expect(
        await client.fetchCoreSlot(id, cancellation: cancellation),
        isNull,
      );
    });
  }
}
