part of 'job.dart';

extension BusinessOrders on BusinessJob {
  Future<List<BusinessChoice>> allOrders() async {
    final result = <BusinessChoice>[];
    for (final action in const [
      BridgeAiBusiness.seatCancel,
      BridgeAiBusiness.venueCancel,
      BridgeAiBusiness.hangzhouCancel,
    ]) {
      result.addAll(await candidates(() => orders(action)));
    }
    more = false;
    return result;
  }

  bool _matchesBooking(String? day, String? start, String? end) {
    final filter = criteria;
    if (filter.day != null && businessDate(day ?? start) == null)
      throw const AiException('无法核对预约日期，未提交。');
    if (filter.day != null && businessDate(day ?? start) != filter.day)
      return false;
    if (filter.period != null && _minute(start) == null)
      throw const AiException('无法核对预约时段，未提交。');
    return inTime(day: day, start: start, end: end);
  }

  bool _matchesVenue(FeaturePresentation? presentation) {
    if (presentation is! CgyyOrderPresentation)
      throw const AiException('缺少场馆预约详情，未提交。');
    return _matchesBooking(
      presentation.reservationDate,
      presentation.reservationStartDate,
      presentation.reservationEndDate,
    );
  }

  Future<List<BusinessChoice>> orders(BridgeAiBusiness op) async {
    final seat = op == BridgeAiBusiness.seatCancel;
    final hz = op == BridgeAiBusiness.hangzhouCancel;
    final data = await read(
      seat
          ? LibbookBookingsKey(page: page)
          : CgyyOrdersKey(page: page - 1, hangzhou: hz),
    );
    final number = page;
    final result = <BusinessChoice>[];
    for (final row in data.details) {
      final p = row.presentation;
      final label = businessLabel([
        if (p is CgyyOrderPresentation) ...[
          p.campusName,
          p.venueName,
          p.siteName,
          p.reservationStartDate,
          p.reservationEndDate,
        ],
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
        if (!_matchesBooking(p.day, p.beginTime, p.endTime)) continue;
        result.add(
          BusinessChoice(
            (op, p.id, data.resolvedRoute, p.status),
            businessLabel([
              p.name,
              p.areaName,
              p.seatNumber,
              p.day,
              p.beginTime,
              p.endTime,
            ]),
            (_, _) => submit(() => writes.libbookCancelBooking(action)),
            facts: {
              TargetField.number: p.id,
              TargetField.name: p.name,
              TargetField.library: p.name,
              TargetField.area: p.areaName,
              TargetField.seat: p.seatNumber,
            },
            verify: () => bookingStatus(p.id, number),
          ),
        );
      } else if (hz) {
        final action = row.action<HangzhouCgyyCancelAction>();
        if (action == null ||
            !action.isUsable ||
            (p is CgyyOrderPresentation && action.orderId != p.id))
          continue;
        if (!_matchesVenue(p)) continue;
        result.add(
          BusinessChoice(
            (op, action.orderId, data.resolvedRoute),
            label,
            (_, reason) => submit(
              () => writes.hangzhouCgyyCancelOrder(action, reason: reason!),
            ),
            reason: true,
            facts: _orderFacts(p),
            verify: () => venueStatus(true, action.orderId, number),
          ),
        );
      } else if (!seat) {
        final action = row.action<CgyyCancelAction>();
        if (action == null ||
            !action.hasCanonicalTarget ||
            (p is CgyyOrderPresentation && action.orderId != p.id))
          continue;
        if (!_matchesVenue(p)) continue;
        result.add(
          BusinessChoice(
            (
              action.targetOrderId,
              data.resolvedRoute,
              action.orderStatus,
              action.checkStatus,
            ),
            label,
            (_, _) => submit(() => writes.cgyyCancelOrder(action)),
            facts: _orderFacts(p),
            verify: () => venueStatus(false, action.orderId, number),
          ),
        );
      }
    }
    return result;
  }

  Future<String?> bookingStatus(String id, int page) async {
    final data = await read(LibbookBookingsKey(page: page));
    final latest = presentations<LibbookBookingPresentation>(
      data,
    ).where((p) => p.id == id);
    return latest.length == 1 ? latest.single.statusName : null;
  }

  Future<String?> venueStatus(bool hz, int id, int page) async {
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

  Future<List<BusinessChoice>> evaluation() async {
    final data = await read(CoreSlotId.evaluation);
    final result = <BusinessChoice>[];
    for (final row in data.details) {
      final action = row.action<EvaluationSubmitAction>();
      if (action == null || !action.hasCanonicalTarget) continue;
      if (row.presentation case EvaluationCoursePresentation(isEvaluated: true))
        continue;
      final target = action.target!;
      result.add(
        BusinessChoice(
          (target.selectionKey, data.resolvedRoute),
          businessLabel([row.title, row.subtitle, '评教提交后不可修改']),
          (_, _) async {
            onPhase?.call(AiPhase.submitting);
            final res = await writes.evaluationSubmitCourses([target]);
            final batch = res.evaluationResult;
            if (batch == null ||
                batch.items.length != 1 ||
                batch.items.single.target.selectionKey != target.selectionKey ||
                batch.outcomeUnknown) {
              outcome = AiPhase.unknown;
              return businessUnknown;
            }
            outcome = switch (batch.items.single.outcome) {
              EvaluationCourseOutcome.success =>
                res.success && batch.success
                    ? AiPhase.applied
                    : AiPhase.unknown,
              EvaluationCourseOutcome.failure => AiPhase.failed,
              EvaluationCourseOutcome.unattempted => AiPhase.skipped,
              EvaluationCourseOutcome.outcomeUnknown => AiPhase.unknown,
            };
            if (outcome == AiPhase.unknown) return businessUnknown;
            if (batch.stoppedForUpdate)
              report(UbaaErrorMapper.fromCode(UbaaErrorCode.updateRequired));
            return batch.items.single.message;
          },
          facts: {
            TargetField.name: row.title,
            TargetField.teacher: row.subtitle,
            if (row.presentation case EvaluationCoursePresentation(
              :final courseId,
            ))
              TargetField.number: courseId,
          },
        ),
      );
    }
    return result;
  }
}

AiBusinessFacts _orderFacts(FeaturePresentation? row) =>
    row is CgyyOrderPresentation
    ? {
        TargetField.number: row.id.toString(),
        TargetField.name: row.siteName,
        TargetField.venue: row.venueName,
        TargetField.space: row.venueSpaceName,
        TargetField.campus: row.campusName,
      }
    : const {};
