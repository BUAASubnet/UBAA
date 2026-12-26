import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/host/session_bindings.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

void main() {
  const identity = CoreSlotId.portalIdentity;
  const network = CoreSlotId.networkUsage;
  for (final failed in [null, identity, network]) {
    final scenario = failed == null ? '两项成功' : '${failed.name} 失败保留旧值';
    test('我的资料和流量分别强制刷新：$scenario', () async {
      final now = DateTime.now();
      final nowSec = now.millisecondsSinceEpoch ~/ 1000;
      NetworkUsage traffic(String used) => NetworkUsage(
        products: [
          NetworkProductUsage(
            productName: '校园网',
            used: CampusAmount(value: used, unit: 'GB'),
          ),
        ],
        remainingExcludesPackages: true,
        fetchedAt: nowSec,
      );
      final cached = CampusAccountSnapshot(
        identity: PortalProfile(
          identity: '本科生',
          department: '原学院',
          fetchedAt: nowSec,
        ),
        network: traffic('8.0'),
      );
      final profile = PortalProfile(
        identity: '研究生',
        department: '新学院',
        fetchedAt: nowSec,
      );
      final usage = traffic('12.5');
      final client = FakeBridgeSessionClient()..cachedCampusAccount = cached;
      final session = AppSession(
        configDir: '/tmp/ubaa-campus-refresh',
        bridge: FakeBridgeAdapter(
          accountClientFactory: (_, _) => client,
          bootstrapByAccount: const {
            'fixture-user': BootstrapData(
              homeTodos: [],
              mutationSeq: 1,
              accountEpoch: 1,
            ),
          },
        ),
        localAccountStore: MemoryLocalAccountStore(
          initialAccount: const LocalAccount(
            id: 'id',
            username: 'fixture-user',
          ),
        ),
      );
      addTearDown(session.dispose);
      await session.bootstrap(triggerStartupRevalidation: false);
      final bindings = HostSessionBindings(session: session);
      addTearDown(bindings.dispose);
      final service = bindings.campusAccountService;
      await service.cached();
      expect(
        bindings.campusOverview.value.identity.data,
        same(cached.identity),
      );
      expect(bindings.campusOverview.value.network.data, same(cached.network));

      final requests = <(CoreSlotId, bool)>[];
      client.onFetchCoreSlot = (id, forceRefresh, _) async {
        if (id != identity && id != network) return null;
        requests.add((id, forceRefresh));
        if (id == failed) throw const BackendException(UbaaErrorCode.timeout);
        return id == identity ? profile : usage;
      };
      final timeout = throwsA(
        isA<UiError>().having((e) => e.code, '错误码', UbaaErrorCode.timeout),
      );
      await Future.wait([
        expectLater(
          service.identity(),
          failed == identity ? timeout : completion(same(profile)),
        ),
        expectLater(
          service.networkUsage(),
          failed == network ? timeout : completion(same(usage)),
        ),
      ]);
      expect(requests, unorderedEquals([(identity, true), (network, true)]));
      final overview = bindings.campusOverview.value;
      expect(
        overview.identity.data,
        same(failed == identity ? cached.identity : profile),
      );
      expect(
        overview.network.data,
        same(failed == network ? cached.network : usage),
      );
      expect(
        overview.identity.errorCode,
        failed == identity ? UbaaErrorCode.timeout : null,
      );
      expect(
        overview.network.errorCode,
        failed == network ? UbaaErrorCode.timeout : null,
      );
      expect(session.store.portalIdentity.value.stale, failed == identity);
      expect(session.store.networkUsage.value.stale, failed == network);
    });
  }
}
