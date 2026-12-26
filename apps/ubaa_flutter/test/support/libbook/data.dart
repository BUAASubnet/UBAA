import 'dart:async';

import 'package:ubaa_app/ubaa_app.dart';
import 'package:ubaa_test_support/ubaa_test_support.dart';

import '../feature_adapter.dart';

final class LibraryTrace {
  final libraryReads = <LibbookKey>[];
  final preparedSeats = <LibbookReserveAction>[];
  final preparedBookings = <(String, int, int)>[];
  Completer<void>? pending;
  bool failNext = false;
  bool emptyNext = false;
  int get commitCalls => preparedSeats.length + preparedBookings.length;
}

FakeBridgeAdapter createLibraryAdapter({
  String state = 'normal',
  LibraryTrace? trace,
  Object Function(LibbookKey, Object)? transform,
}) {
  final log = trace ?? LibraryTrace();
  return featureAdapter(
    read: (_, _) =>
        const FeatureResult.empty(resolvedRoute: ConnectionMode.direct),
    readLibrary: (query) async {
      log.libraryReads.add(query);
      final gate = log.pending;
      if (gate != null) await gate.future;
      if (identical(log.pending, gate)) log.pending = null;
      if (log.failNext ||
          (state == 'first-error' && log.libraryReads.length == 1)) {
        log.failNext = false;
        throw const BackendException(UbaaErrorCode.networkError);
      }
      if (log.emptyNext || state == 'empty') {
        log.emptyNext = false;
        return emptyLibraryData(query);
      }
      final result = libraryData(query, state);
      return transform?.call(query, result) ?? result;
    },
    configure: (client) {
      client.onLibbookReserve = (action) async {
        log.preparedSeats.add(action);
        return const ActionResult(
          operation: WriteOperation.libbookReserve,
          success: true,
          message: '合成操作已提交',
        );
      };
      client.onLibbookCancelBooking = (action) async {
        log.preparedBookings.add((action.bookingId, action.page, action.limit));
        return const ActionResult(
          operation: WriteOperation.libbookCancelBooking,
          success: true,
          message: '合成操作已提交',
        );
      };
    },
  );
}

Object emptyLibraryData(LibbookKey key) => switch (key) {
  LibbookLibrariesKey() => const ReadResult<List<LibBookLibrary>>(
    data: <LibBookLibrary>[],
    resolvedRoute: ConnectionMode.direct,
  ),
  LibbookAreasKey() => const ReadResult<List<LibBookArea>>(
    data: <LibBookArea>[],
    resolvedRoute: ConnectionMode.direct,
  ),
  LibbookAreaDetailKey(:final areaId) => ReadResult<LibBookAreaSchedule>(
    data: LibBookAreaSchedule(id: areaId, name: '', days: const []),
    resolvedRoute: ConnectionMode.direct,
  ),
  LibbookSeatsKey() => const ReadResult<List<LibBookSeat>>(
    data: <LibBookSeat>[],
    resolvedRoute: ConnectionMode.direct,
  ),
  LibbookBookingsKey(:final page, :final limit) =>
    ReadResult<LibBookBookingsPage>(
      data: LibBookBookingsPage(
        complete: true,
        bookings: const <LibBookBooking>[],
        page: page,
        limit: limit,
        total: 0,
      ),
      resolvedRoute: ConnectionMode.direct,
      pagination: PageInfo(page: page, size: limit, total: 0),
    ),
};

Object libraryData(LibbookKey key, String state) {
  String label(String value) =>
      state == 'long' ? '$value——跨学科协作学习与讨论空间长名称' : value;
  switch (key) {
    case LibbookLibrariesKey():
      return ReadResult<List<LibBookLibrary>>(
        resolvedRoute: ConnectionMode.direct,
        data: [
          for (final id in ['library-a', 'library-b'])
            LibBookLibrary(
              id: id,
              name: label(id == 'library-a' ? '合成甲馆' : '合成乙馆'),
              freeNum: 3,
              totalNum: 40,
              storeys: [
                LibBookStorey(
                  id: '$id-floor-1',
                  name: label('一层'),
                  freeNum: 1,
                  totalNum: 20,
                ),
                LibBookStorey(
                  id: '$id-floor-2',
                  name: label('二层'),
                  freeNum: 2,
                  totalNum: 20,
                ),
              ],
            ),
        ],
      );
    case LibbookAreasKey():
      final parent = key.premisesId;
      final floor = key.storeyId!;
      return ReadResult<List<LibBookArea>>(
        resolvedRoute: ConnectionMode.direct,
        data: [
          for (final index in [1, 2])
            LibBookArea(
              id: state == 'map' && index == 1 ? '8' : '$floor-area-$index',
              name: label('安静阅览区 $index'),
              areaName: '合成校区',
              premisesId: state == 'missing-parents'
                  ? ''
                  : state == 'conflicting-parents'
                  ? 'other-library'
                  : parent,
              storeyId: state == 'missing-parents' ? '' : floor,
              freeNum: 1,
              totalNum: 10,
            ),
        ],
      );
    case LibbookAreaDetailKey():
      return ReadResult<LibBookAreaSchedule>(
        resolvedRoute: ConnectionMode.direct,
        data: LibBookAreaSchedule(
          id: key.areaId,
          name: label('分区时段'),
          days: [
            for (final day in ['2026-09-04', '2026-09-05'])
              LibBookDaySchedule(
                bookStart: '00:00',
                bookEnd: '23:59',
                bookClose: '23:59',
                day: day,
                timeSlots: const [
                  LibBookTimeSlot(
                    id: 'segment-a',
                    start: '08:00',
                    end: '10:00',
                    label: '上午',
                  ),
                  LibBookTimeSlot(
                    id: 'segment-b',
                    start: '14:00',
                    end: '16:00',
                    label: '下午',
                  ),
                ],
              ),
          ],
        ),
      );
    case LibbookSeatsKey():
      return ReadResult<List<LibBookSeat>>(
        resolvedRoute: ConnectionMode.direct,
        data: [
          for (final i in List.generate(state == 'many' ? 42 : 8, (i) => i))
            LibBookSeat(
              id: 'seat-$i',
              name: label('合成座位 ${i + 1}'),
              no: 'A${i + 1}',
              status: i % 3 == 0
                  ? 1
                  : i % 3 == 1
                  ? 2
                  : null,
              statusName: i % 3 == 0
                  ? '空闲'
                  : i % 3 == 1
                  ? '使用中'
                  : '未知',
              reserveEligibility: i % 3 == 0
                  ? ActionEligibility.allowed
                  : i % 3 == 1
                  ? ActionEligibility.denied
                  : ActionEligibility.unknown,
              reserveTarget: i % 3 == 2 ? null : 'canonical-seat-$i',
            ),
        ],
      );
    case LibbookBookingsKey(:final page, limit: final size):
      final all = [
        for (final index in [1, 2, 3])
          LibBookBooking(
            id: 'booking-$index',
            nameMerge: label('合成甲馆 · 一层'),
            areaName: '安静阅览区',
            seatNo: 'A$index',
            day: '2026-09-04',
            beginTime: '08:00',
            endTime: '10:00',
            status: index == 3
                ? null
                : index == 2
                ? 6
                : 1,
            statusName: index == 3
                ? '未知'
                : index == 2
                ? '已结束'
                : '有效',
            cancelEligibility: index == 1
                ? ActionEligibility.allowed
                : index == 2
                ? ActionEligibility.denied
                : ActionEligibility.unknown,
            cancelTarget: 'canonical-booking-$index',
          ),
      ];
      final items = all.skip((page - 1) * size).take(size).toList();
      return ReadResult<LibBookBookingsPage>(
        resolvedRoute: ConnectionMode.direct,
        data: LibBookBookingsPage(
          complete: true,
          bookings: items,
          page: page,
          limit: size,
          total: 3,
        ),
        pagination: PageInfo(
          page: page,
          size: size,
          total: 3,
          hasMore: page * size < 3,
        ),
      );
  }
}
