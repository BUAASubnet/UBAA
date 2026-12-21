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
  FeatureResult Function(LibbookKey, FeatureResult)? transform,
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
        return const FeatureResult.empty(resolvedRoute: ConnectionMode.direct);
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

FeatureResult libraryData(LibbookKey key, String state) {
  FeaturePagination? pagination;
  String label(String value) =>
      state == 'long' ? '$value——跨学科协作学习与讨论空间长名称' : value;
  FeatureDetail item(
    String title,
    SpaceRecord p, {
    List<FeatureAction> actions = const [],
  }) => FeatureDetail(
    title: title,
    space: p,
    actions: actions,
    fields: const [
      FeatureField(label: '馆 ID', value: 'wrong-display-library'),
      FeatureField(label: '分区 ID', value: 'wrong-display-area'),
    ],
  );
  List<FeatureDetail> details;
  switch (key) {
    case LibbookLibrariesKey():
      details = [
        for (final id in ['library-a', 'library-b'])
          item(
            '错误展示馆名',
            LibbookLibraryRecord(
              id: id,
              name: label(id == 'library-a' ? '合成甲馆' : '合成乙馆'),
              freeNum: 3,
              totalNum: 40,
              queryDate: key.day,
              storeys: [
                LibbookStoreyPresentation(
                  id: '$id-floor-1',
                  name: label('一层'),
                  freeNum: 1,
                  totalNum: 20,
                ),
                LibbookStoreyPresentation(
                  id: '$id-floor-2',
                  name: label('二层'),
                  freeNum: 2,
                  totalNum: 20,
                ),
              ],
            ),
          ),
      ];
    case LibbookAreasKey():
      final parent = key.premisesId;
      final floor = key.storeyId!;
      details = [
        for (final index in [1, 2])
          item(
            label('安静阅览区 $index'),
            LibbookAreaRecord(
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
              queryDate: key.day,
            ),
          ),
      ];
    case LibbookAreaDetailKey():
      details = [
        item(
          label('分区时段'),
          LibbookAreaScheduleRecord(
            id: key.areaId,
            name: label('分区时段'),
            days: [
              for (final day in ['2026-09-04', '2026-09-05'])
                LibbookDaySchedulePresentation(
                  bookStart: '00:00',
                  bookEnd: '23:59',
                  bookClose: '23:59',
                  day: day,
                  timeSlots: const [
                    LibbookTimeSlotPresentation(
                      id: 'segment-a',
                      start: '08:00',
                      end: '10:00',
                      label: '上午',
                    ),
                    LibbookTimeSlotPresentation(
                      id: 'segment-b',
                      start: '14:00',
                      end: '16:00',
                      label: '下午',
                    ),
                  ],
                ),
            ],
          ),
        ),
      ];
    case LibbookSeatsKey():
      details = [
        for (final i in List.generate(state == 'many' ? 42 : 8, (i) => i))
          item(
            '座位 ${i + 1}',
            LibbookSeatRecord(
              id: 'seat-$i',
              name: label('合成座位 ${i + 1}'),
              number: 'A${i + 1}',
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
              areaId: key.areaId,
              queryDate: key.day,
              segment: key.segment,
              startTime: key.startTime,
              endTime: key.endTime,
            ),
            actions: i % 3 == 2
                ? const []
                : [
                    LibbookReserveAction(
                      areaId: key.areaId,
                      seatId: 'canonical-seat-$i',
                      day: key.day,
                      segment: key.segment,
                      startTime: key.startTime,
                      endTime: key.endTime,
                      eligibility: i % 3 == 0
                          ? ActionEligibility.allowed
                          : ActionEligibility.denied,
                    ),
                  ],
          ),
      ];
    case LibbookBookingsKey(:final page, limit: final size):
      final all = [
        for (final index in [1, 2, 3])
          item(
            label('合成甲馆 · 一层'),
            LibbookBookingRecord(
              id: 'booking-$index',
              name: label('合成甲馆 · 一层'),
              areaName: '安静阅览区',
              seatNumber: 'A$index',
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
            ),
            actions: [
              LibbookCancelAction(
                bookingId: 'canonical-booking-$index',
                page: page,
                limit: size,
                eligibility: index == 1
                    ? ActionEligibility.allowed
                    : index == 2
                    ? ActionEligibility.denied
                    : ActionEligibility.unknown,
              ),
            ],
          ),
      ];
      details = all.skip((page - 1) * size).take(size).toList();
      pagination = FeaturePagination(
        page: page,
        size: size,
        total: 3,
        hasMore: page * size < 3,
      );
  }
  if (details.isEmpty) {
    return FeatureResult.empty(
      resolvedRoute: ConnectionMode.direct,
      pagination: pagination,
    );
  }
  return FeatureResult.success(
    summary: '显式合成图书馆数据',
    details: details,
    resolvedRoute: ConnectionMode.direct,
    pagination: pagination,
  );
}
