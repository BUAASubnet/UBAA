import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../feature_adapter.dart';

final class RoomTrace {
  final roomReads = <FeatureQuery>[];
  final preparedRooms = <CgyySubmitInput>[];
  int commitCalls = 0;
  bool emptyNext = false;
}

FakeBridgeAdapter createRoomAdapter({
  String state = 'normal',
  RoomTrace? trace,
}) {
  final log = trace ?? RoomTrace();
  return featureAdapter(
    read: (_, _) =>
        const FeatureResult.empty(resolvedRoute: ConnectionMode.direct),
    readCgyy: (key) {
      log.roomReads.add(_queryFor(key));
      if (log.emptyNext || state == 'empty') {
        log.emptyNext = false;
        return _emptyFor(key);
      }
      return _roomData(key, state);
    },
    configure: (client) {
      client.onCgyySubmitReservation = (input) async {
        log.preparedRooms.add(input);
        log.commitCalls++;
        return const ActionResult(
          operation: WriteOperation.cgyySubmitReservation,
          success: true,
          message: '合成操作已提交',
        );
      };
      client.onCgyyCancelOrder = (id) async {
        log.commitCalls++;
        return const ActionResult(
          operation: WriteOperation.cgyyCancelOrder,
          success: true,
          message: '合成操作已提交',
        );
      };
    },
  );
}

FeatureQuery _queryFor(CgyyKey key) => switch (key) {
  CgyySitesKey() => const FeatureQuery(view: FeatureQueryView.summary),
  CgyyDayKey(:final siteId, :final date) => FeatureQuery(
    view: FeatureQueryView.cgyyDayInfo,
    siteId: siteId,
    date: DateTime.tryParse(date),
  ),
  CgyyOrderDetailKey(:final orderId) => FeatureQuery(
    view: FeatureQueryView.cgyyOrderDetail,
    orderId: orderId,
  ),
  CgyyOrdersKey(:final page, :final size) => FeatureQuery(
    view: FeatureQueryView.cgyyOrders,
    page: page,
    size: size,
  ),
};

Object _emptyFor(CgyyKey key) => switch (key) {
  CgyySitesKey() => const ReadResult<List<CgyyVenueSite>>(
    data: <CgyyVenueSite>[],
    resolvedRoute: ConnectionMode.direct,
  ),
  CgyyDayKey(:final siteId, :final date) => ReadResult<CgyyDayInfo>(
    data: CgyyDayInfo(
      venueSiteId: siteId,
      reservationDate: date,
      availableDates: const <String>[],
      timeSlots: const <CgyyTimeSlot>[],
      spaces: const <CgyySpaceAvailability>[],
    ),
    resolvedRoute: ConnectionMode.direct,
  ),
  CgyyOrderDetailKey(:final orderId) => ReadResult<CgyyOrder>(
    data: CgyyOrder(id: orderId, cancelEligibility: ActionEligibility.unknown),
    resolvedRoute: ConnectionMode.direct,
  ),
  CgyyOrdersKey(:final page, :final size) => ReadResult<CgyyOrdersPage>(
    data: CgyyOrdersPage(
      complete: true,
      content: const <CgyyOrder>[],
      totalElements: 0,
      totalPages: 0,
      size: size,
      number: page,
    ),
    resolvedRoute: ConnectionMode.direct,
    pagination: PageInfo(page: page + 1, size: size <= 0 ? 1 : size, total: 0),
  ),
};

Object _roomData(CgyyKey key, String state) {
  final suffix = state == 'long' ? '——跨学科协作学习与讨论空间长名称' : '';
  switch (key) {
    case CgyySitesKey():
      return ReadResult<List<CgyyVenueSite>>(
        resolvedRoute: ConnectionMode.direct,
        data: [
          for (final id in [7, 17])
            CgyyVenueSite(
              id: id,
              siteName: '一层$suffix',
              venueName: '${id == 7 ? '合成甲楼' : '合成乙楼'}$suffix',
              campusName: id == 7 ? '学院路校区' : '沙河校区',
              seatCount: 40,
            ),
        ],
      );
    case CgyyDayKey(:final siteId, :final date):
      final site = siteId == 0 ? 7 : siteId;
      final times = [
        for (final entry in [
          (9, '08:00', '09:00'),
          (3, '09:00', '10:00'),
          (8, '10:00', '11:00'),
          (12, '11:00', '12:00'),
        ])
          CgyyTimeSlot(
            id: entry.$1,
            beginTime: entry.$2,
            endTime: entry.$3,
            label: '${entry.$2}–${entry.$3}',
          ),
      ];
      final roomCount = state == 'many' ? 42 : 3;
      final spaces = List.generate(
        roomCount,
        (i) => CgyySpaceAvailability(
          spaceId: i + 4,
          spaceName: i == 2 ? '无时段房间$suffix' : '合成研讨室 ${i + 1}$suffix',
          venueSiteId: site,
          venueSpaceGroupId: 2,
          slots: i == 2
              ? const <CgyySlotStatus>[]
              : [
                  for (var t = 0; t < times.length; t++)
                    CgyySlotStatus(
                      timeId: times[t].id,
                      reservationStatus: t == 2 ? null : 1,
                      reservationEligibility: t < 2
                          ? ActionEligibility.allowed
                          : t == 2
                          ? ActionEligibility.unknown
                          : ActionEligibility.denied,
                      reservationTarget: t < 2
                          ? CgyyReservationTarget(
                              venueSiteId: site,
                              reservationDate: date,
                              spaceId: i + 4,
                              timeId: times[t].id,
                              venueSpaceGroupId: 2,
                              timeOrdinal: t,
                            )
                          : null,
                    ),
                ],
        ),
      );
      return ReadResult<CgyyDayInfo>(
        resolvedRoute: ConnectionMode.direct,
        data: CgyyDayInfo(
          venueSiteId: site,
          reservationDate: date,
          availableDates: const ['2026-09-04', '2026-09-05'],
          timeSlots: times,
          spaces: spaces,
          reservationTotalNum: 8,
        ),
      );
    case CgyyOrdersKey(:final page, :final size):
      final all = _orders(state, suffix);
      final reqPage = page < 0 ? 0 : page;
      final reqSize = size.clamp(1, 100);
      final totalPages = (all.length / reqSize).ceil();
      final slice = all.skip(reqPage * reqSize).take(reqSize).toList();
      return ReadResult<CgyyOrdersPage>(
        resolvedRoute: ConnectionMode.direct,
        data: CgyyOrdersPage(
          complete: true,
          content: slice,
          totalElements: all.length,
          totalPages: totalPages,
          size: reqSize,
          number: reqPage,
        ),
        pagination: PageInfo(
          page: reqPage + 1,
          size: reqSize,
          total: all.length,
          totalPages: totalPages,
          hasMore: (reqPage + 1) * reqSize < all.length,
        ),
      );
    case CgyyOrderDetailKey(:final orderId):
      final all = _orders(state, suffix);
      final match = all.where((o) => o.id == orderId).firstOrNull;
      return ReadResult<CgyyOrder>(
        resolvedRoute: ConnectionMode.direct,
        data:
            match ??
            CgyyOrder(id: 0, cancelEligibility: ActionEligibility.unknown),
      );
  }
}

List<CgyyOrder> _orders(String state, String suffix) => [
  for (final id
      in state == 'paged' ? List.generate(45, (i) => 101 + i) : [101, 102, 103])
    CgyyOrder(
      id: id,
      venueSiteId: 7,
      reservationDate: '2026-09-04',
      reservationDateDetail: '2026-09-04 08:00–10:00',
      venueName: '合成甲楼$suffix',
      venueSpaceName: '合成研讨室 1$suffix',
      theme: state == 'paged' ? '连续订单$id' : '课程讨论$suffix',
      purposeTypeName: '学习类',
      joinerNum: 2,
      orderStatus: id == 102 ? 2 : 1,
      checkStatus: id == 103 ? null : 1,
      cancelEligibility: id == 101
          ? ActionEligibility.allowed
          : id == 102
          ? ActionEligibility.denied
          : ActionEligibility.unknown,
      cancelTarget: id == 101 ? CgyyCancelOrderTarget(orderId: id) : null,
      cancelledTarget: id == 102 ? CgyyCancelOrderTarget(orderId: id) : null,
    ),
];
