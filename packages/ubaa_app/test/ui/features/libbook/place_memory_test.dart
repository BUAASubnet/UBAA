import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/src/ui/features/libbook/reservation_view.dart';
import 'package:ubaa_app/src/ui/shared/place_memory.dart';
import 'package:ubaa_app/ubaa_app.dart'
    show
        DynamicResourceKey,
        LibbookAreaDetailKey,
        LibbookAreasKey,
        LibbookLibrariesKey,
        ResourceStore;
import 'package:ubaa_test_support/ubaa_test_support.dart'
    show FakeBridgeSessionClient;

void main() {
  for (final exists in [true, false]) {
    testWidgets('楼馆楼层分区依次恢复，选项存在=$exists', (tester) async {
      final queries = <DynamicResourceKey>[];
      final values = {
        UiPlaceKeys.libbookLibrary: exists ? '馆2' : '已删除馆',
        UiPlaceKeys.libbookStorey: exists ? '层2' : '已删除层',
        UiPlaceKeys.libbookArea: exists ? '区2' : '已删除区',
      };
      final client = FakeBridgeSessionClient()
        ..onFetchDynamicSlot = (key, _, _) async {
          queries.add(key);
          return switch (key) {
            LibbookLibrariesKey() => ReadResult<List<LibBookLibrary>>(
              data: [
                for (final id in ['馆1', '馆2'])
                  LibBookLibrary(
                    id: id,
                    name: id,
                    freeNum: 2,
                    totalNum: 2,
                    storeys: const [
                      LibBookStorey(
                        id: '层1',
                        name: '一层',
                        freeNum: 1,
                        totalNum: 1,
                      ),
                      LibBookStorey(
                        id: '层2',
                        name: '二层',
                        freeNum: 1,
                        totalNum: 1,
                      ),
                    ],
                  ),
              ],
              resolvedRoute: ConnectionMode.direct,
            ),
            LibbookAreasKey(:final premisesId, :final storeyId) =>
              ReadResult<List<LibBookArea>>(
                data: [
                  for (final id in ['区1', '区2'])
                    LibBookArea(
                      id: id,
                      name: id,
                      areaName: id,
                      premisesId: premisesId,
                      storeyId: storeyId ?? '',
                      freeNum: 1,
                      totalNum: 1,
                    ),
                ],
                resolvedRoute: ConnectionMode.direct,
              ),
            LibbookAreaDetailKey(:final areaId) =>
              ReadResult<LibBookAreaSchedule>(
                data: LibBookAreaSchedule(
                  id: areaId,
                  name: areaId,
                  days: const [],
                ),
                resolvedRoute: ConnectionMode.direct,
              ),
            _ => null,
          };
        };
      final store = ResourceStore(client: client);
      addTearDown(store.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: UiPlaceMemory(
            values: values,
            onChanged: (key, value) => values[key] = value,
            child: Scaffold(
              body: LibbookReservationView(store: store, cacheEpoch: 0),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final areasKey = queries.whereType<LibbookAreasKey>().single;
      final detailKey = queries.whereType<LibbookAreaDetailKey>().single;
      expect(areasKey.premisesId, exists ? '馆2' : '馆1');
      expect(areasKey.storeyId, exists ? '层2' : '层1');
      expect(detailKey.areaId, exists ? '区2' : '区1');
    });
  }
}
