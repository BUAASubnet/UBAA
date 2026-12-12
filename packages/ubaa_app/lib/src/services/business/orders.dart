part of '../assistant_business.dart';

extension on _Job {
  Future<List<_Choice>> orders(BridgeAiBusiness op) async {
    final seat = op == BridgeAiBusiness.seatCancel;
    final hz = op == BridgeAiBusiness.hangzhouCancel;
    final data = await read(
      seat
          ? LibbookBookingsKey(page: page)
          : CgyyOrdersKey(page: page - 1, hangzhou: hz),
    );
    final result = <_Choice>[];
    for (final row in data.details) {
      final p = row.presentation;
      final label = businessLabel([
        row.title,
        row.subtitle,
        for (final field in row.fields) '${field.label}：${field.value}',
      ]);
      if (seat && p is LibbookBookingPresentation) {
        final action = row.action<LibbookCancelAction>();
        if (action == null ||
            action.eligibility != ActionEligibility.allowed ||
            action.page != page ||
            action.limit <= 0 ||
            action.bookingId.isEmpty ||
            action.bookingId != p.id)
          continue;
        result.add(
          _Choice(
            (p.id, data.resolvedRoute, p.status),
            businessLabel([
              p.name,
              p.areaName,
              p.seatNumber,
              p.day,
              p.beginTime,
              p.endTime,
            ]),
            (_, _) => receipt(writes.libbookCancelBooking(action)),
            verify: () => bookingStatus(p.id),
          ),
        );
      } else if (hz) {
        final action = row.action<HangzhouCgyyCancelAction>();
        if (action == null || !action.isUsable) continue;
        result.add(
          _Choice(
            (action.orderId, data.resolvedRoute),
            label,
            (_, reason) => receipt(
              writes.hangzhouCgyyCancelOrder(action, reason: reason!),
            ),
            reason: true,
            verify: () => venueStatus(true, action.orderId),
          ),
        );
      } else if (!seat) {
        final action = row.action<CgyyCancelAction>();
        if (action == null || !action.hasCanonicalTarget) continue;
        result.add(
          _Choice(
            (
              action.targetOrderId,
              data.resolvedRoute,
              action.orderStatus,
              action.checkStatus,
            ),
            label,
            (_, _) => receipt(writes.cgyyCancelOrder(action)),
            verify: () => venueStatus(false, action.orderId),
          ),
        );
      }
    }
    return result;
  }

  Future<String?> bookingStatus(String id) async {
    final data = await read(LibbookBookingsKey(page: page));
    final latest = presentations<LibbookBookingPresentation>(
      data,
    ).where((p) => p.id == id);
    return latest.length == 1 ? latest.single.statusName : null;
  }

  Future<String?> venueStatus(bool hz, int id) async {
    final latest = await read(CgyyOrdersKey(page: page - 1, hangzhou: hz));
    for (final row in latest.details) {
      if (!hz &&
          row.action<CgyyCancelAction>()?.confirmsCancellationOf(id) == true)
        return '订单已取消。';
      if (row.presentation case final CgyyOrderPresentation p when p.id == id)
        return p.statusText;
      if (hz && row.action<HangzhouCgyyCancelAction>()?.orderId == id)
        return '杭州预约列表仍显示这笔订单可取消。';
    }
    return null;
  }

  Future<List<_Choice>> evaluation() async {
    final data = await read(CoreSlotId.evaluation);
    final result = <_Choice>[];
    for (final row in data.details) {
      final action = row.action<EvaluationSubmitAction>();
      if (action == null || !action.hasCanonicalTarget) continue;
      if (row.presentation case EvaluationCoursePresentation(isEvaluated: true))
        continue;
      final target = action.target!;
      result.add(
        _Choice(
          (target.selectionKey, data.resolvedRoute),
          businessLabel([row.title, row.subtitle, '评教提交后不可修改']),
          (_, _) async {
            final res = await writes.evaluationSubmitCourses([target]);
            final batch = res.evaluationResult;
            if (batch == null ||
                batch.items.length != 1 ||
                batch.items.single.target.selectionKey != target.selectionKey ||
                batch.outcomeUnknown)
              return _unknown;
            if (batch.stoppedForUpdate)
              owner.report(
                UbaaErrorMapper.fromCode(UbaaErrorCode.updateRequired),
              );
            return batch.items.single.message;
          },
        ),
      );
    }
    return result;
  }
}
