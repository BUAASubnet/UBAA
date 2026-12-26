import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/live_bridge_dynamic_local.dart';
import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

const _route = ConnectionMode.direct;
const _time = 1796601600;

void main() {
  test('学期成绩缓存保留部分失败和原始读取证据', () async {
    final client = _CachedClient(
      #grades,
      Future.value(const (
        GradeData(termCode: 'T2', grades: []),
        BridgeReadMeta(
          origin: BridgeReadOrigin.cached,
          failedSubscopes: [],
          route: ConnectionMode.webVpn,
          fetchedAt: _time,
          complete: false,
        ),
      )),
    );
    final result =
        await readLiveLocalDynamicSlot(
              client,
              const GradesTermKey('T2'),
              accountId: 'fixture',
            )
            as ReadResult<GradeData>;
    expect(result.partialError?.code, UbaaErrorCode.upstreamUnavailable);
    expect(result.evidence?.origin, DataOrigin.persisted);
    expect(result.evidence?.complete, isFalse);
    expect(result.resolvedRoute, ConnectionMode.webVpn);
    expect(client.arguments, {#term: 'T2', #mode: BridgeReadMode.cached});
  });

  test('座位读取、展示与预约动作使用同一分区、日期和时段', () async {
    final client = _CachedClient(
      #libbookSeats,
      Future.value(const (
        [
          LibBookSeat(
            id: 'seat',
            name: '窗口',
            no: '23',
            statusName: '可预约',
            reserveEligibility: ActionEligibility.allowed,
            reserveTarget: 'target',
          ),
        ],
        BridgeReadMeta(
          origin: BridgeReadOrigin.online,
          route: _route,
          complete: true,
          failedSubscopes: [],
          decision: BridgeRouteDecision(
            initialRoute: _route,
            resolvedRoute: _route,
            network: NetworkState.campus,
            usedFallback: false,
          ),
        ),
      )),
    );
    final store = ResourceStore();
    addTearDown(store.dispose);
    final target = FeatureTargets(store, DateTime.now).resolve(
      FeatureId.libbook,
      FeatureQuery(
        view: FeatureQueryView.libbookSeats,
        areaId: 'area',
        date: DateTime(2026, 12, 28),
        segment: '上午',
        startTime: '08:00',
        endTime: '10:00',
      ),
    );
    final key = target as LibbookSeatsKey;
    final session = LiveBridgeSessionClient(client, configDir: 'fixture');
    final result =
        await session.fetchDynamicSlot(key) as ReadResult<List<LibBookSeat>>;
    final seat = result.data.single;
    final action = seat.reserveAction(
      areaId: key.areaId,
      day: key.day,
      segment: key.segment,
      startTime: key.startTime,
      endTime: key.endTime,
      writesEnabled: true,
    )!;
    expect(client.arguments, {
      #areaId: 'area',
      #day: '2026-12-28',
      #startTime: '08:00',
      #endTime: '10:00',
    });
    expect(
      (key.areaId, key.day, key.segment, key.startTime, key.endTime),
      ('area', '2026-12-28', '上午', '08:00', '10:00'),
    );
    expect(
      (
        action.areaId,
        action.day,
        action.segment,
        action.startTime,
        action.endTime,
        action.seatId,
      ),
      ('area', '2026-12-28', '上午', '08:00', '10:00', 'target'),
    );
  });
}

final class _CachedClient implements BridgeClient {
  _CachedClient(this.method, this.record);
  final Symbol method;
  final Object record;
  late Map<Symbol, dynamic> arguments;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    expect(invocation.memberName, method);
    arguments = invocation.namedArguments;
    return record;
  }
}
