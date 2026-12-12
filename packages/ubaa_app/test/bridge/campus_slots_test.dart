import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('资料和流量槽位分别读取本地分区和在线接口', () async {
    final bridge = _CampusClient();
    final client = LiveBridgeSessionClient(bridge, configDir: 'fixture');
    expect(await client.readLocalCoreSlot(CoreSlotId.portalIdentity), isNull);
    expect(await client.readLocalCoreSlot(CoreSlotId.networkUsage), isNull);

    final profile =
        await client.fetchCoreSlot(CoreSlotId.portalIdentity) as PortalIdentity;
    final usage =
        await client.fetchCoreSlot(CoreSlotId.networkUsage) as NetworkUsage;
    expect((profile.identity, profile.department), ('研究生', '计算机学院'));
    expect(usage.products.single.used.value, '12.50');
    expect(usage.remainingExcludesPackages, isFalse);
    expect(bridge.reads, [
      BridgeCampusCacheQuery.profile,
      BridgeCampusCacheQuery.networkUsage,
      #portalProfile,
      #networkUsage,
    ]);
  });
}

final class _CampusClient implements BridgeClient {
  final reads = <Object>[];
  static const _route = BridgeRouteDecision(
    initialRoute: BridgeConnectionMode.direct,
    resolvedRoute: BridgeConnectionMode.direct,
    network: BridgeNetworkState.campus,
    usedFallback: false,
  );

  @override
  Future<BridgeCachedCampusSection?> readCampusCached({
    required BridgeCampusCacheQuery query,
  }) async {
    reads.add(query);
    return null;
  }

  @override
  Future<BridgePortalProfileResult> portalProfile() async {
    reads.add(#portalProfile);
    return const BridgePortalProfileResult(
      data: BridgePortalProfile(
        identity: '研究生',
        department: '计算机学院',
        fetchedAt: 1796601600,
      ),
      route: _route,
    );
  }

  @override
  Future<BridgeNetworkUsageResult> networkUsage() async {
    reads.add(#networkUsage);
    return const BridgeNetworkUsageResult(
      data: BridgeNetworkUsage(
        products: [
          BridgeNetworkProductUsage(
            productName: '校园网',
            used: BridgeCampusAmount(value: '12.50', unit: 'GB'),
          ),
        ],
        remainingExcludesPackages: false,
        fetchedAt: 1796601600,
      ),
      route: _route,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw StateError('意外的读取：${invocation.memberName}');
}
