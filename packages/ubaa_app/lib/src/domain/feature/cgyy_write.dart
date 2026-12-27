import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        ActionEligibility,
        CgyyDayInfo,
        CgyyOrder,
        CgyyOrderState,
        CgyySlotStatus,
        cgyyOrderState;

import '../write/actions.dart';

export 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        CgyyCancelOrderTarget,
        CgyyDayInfo,
        CgyyOrder,
        CgyyOrdersPage,
        CgyyPurposeSource,
        CgyyPurposeType,
        CgyyPurposeTypes,
        CgyyReservationTarget,
        CgyySlotStatus,
        CgyySpaceAvailability,
        CgyyTimeSlot,
        CgyyVenueSite,
        cgyyOrderState;

/// 优先调用 Rust 权威分类；纯 Dart 单元测试未初始化原生桥时回退到同一规则。
CgyyOrderState resolveCgyyOrderState({int? orderStatus, int? checkStatus}) {
  try {
    return cgyyOrderState(orderStatus: orderStatus, checkStatus: checkStatus);
  } on StateError {
    return switch ((orderStatus, checkStatus)) {
      (2, _) => CgyyOrderState.cancelled,
      (_, final int status) when status < 0 => CgyyOrderState.rejected,
      (_, final int status) when status >= 2 && status <= 6 =>
        CgyyOrderState.pending,
      (1, 1) => CgyyOrderState.established,
      _ => CgyyOrderState.unknown,
    };
  }
}

String? cgyyCheckStatusText(int? status) => switch (status) {
  1 => '审批通过',
  2 => '待辅导员审批',
  -2 => '辅导员审批驳回',
  3 => '待副书记/副处长审批',
  -3 => '副书记/副处长审批驳回',
  4 => '待宣传部审批',
  -4 => '宣传部审批驳回',
  5 => '待国交处备案',
  -5 => '国交处备案驳回',
  6 => '待教务处审批',
  -6 => '教务处驳回',
  _ => null,
};

String cgyyReserveActionKey(CgyyReserveAction action) =>
    '${action.venueSiteId}:${action.reservationDate.trim()}:${action.spaceId}:'
    '${action.venueSpaceGroupId ?? ''}:${action.timeId}:${action.timeOrdinal}';

extension CgyyOrderWriteX on CgyyOrder {
  CgyyOrderState get orderState =>
      resolveCgyyOrderState(orderStatus: orderStatus, checkStatus: checkStatus);

  String? get checkStatusText => cgyyCheckStatusText(checkStatus);

  String statusText({bool hangzhou = false}) {
    if (hangzhou) {
      if ((checkStatus ?? 0) < 0) {
        return checkStatusText ?? '审批驳回';
      }
      return switch (orderStatus) {
        2 => '已取消',
        1 when checkStatus == 1 => '审批通过',
        1 when (checkStatus ?? 0) > 0 => '待审批',
        3 => '占用',
        1 => '正常',
        final value => value == null ? '未知' : '未知($value)',
      };
    }
    return switch (orderState) {
      CgyyOrderState.established => '审批通过',
      CgyyOrderState.pending => '待审批',
      CgyyOrderState.rejected => checkStatusText ?? '审批驳回',
      CgyyOrderState.cancelled => '已取消',
      CgyyOrderState.unknown => '状态待核对',
    };
  }

  /// 仅在在线且可写观测下派生北京取消能力，保留 Core 给出的 canonical target 与取消证明。
  CgyyCancelAction? cancelAction({required bool writesEnabled}) {
    if (!writesEnabled || id <= 0) return null;
    return CgyyCancelAction(
      orderId: id,
      state: orderState,
      targetOrderId: cancelTarget?.orderId,
      cancelledTargetOrderId: cancelledTarget?.orderId,
      eligibility: cancelEligibility,
    );
  }

  /// 杭州订单取消入口只排除明确已取消或已结束的订单；能否取消最终由场馆系统决定。
  HangzhouCgyyCancelAction? hangzhouCancelAction({
    required bool writesEnabled,
    DateTime? now,
  }) {
    if (!writesEnabled || id <= 0) return null;
    final current = now ?? DateTime.now();
    final end = DateTime.tryParse(
      (reservationEndDate ?? '').trim().replaceFirst(' ', 'T'),
    );
    final cancelled = orderStatus == 2 || (checkStatus ?? 0) < 0;
    final action = HangzhouCgyyCancelAction(
      orderId: id,
      eligibility: cancelled || (end != null && !current.isBefore(end))
          ? ActionEligibility.denied
          : ActionEligibility.allowed,
    );
    return action.isUsable ? action : null;
  }
}

extension CgyySlotStatusWriteX on CgyySlotStatus {
  /// 可预约且目标各编号齐全时，才生成可提交的预约动作。
  CgyyReserveAction? reserveAction({required bool writesEnabled}) {
    if (!writesEnabled) return null;
    final target = reservationTarget;
    if (reservationEligibility != ActionEligibility.allowed ||
        target == null ||
        target.venueSiteId <= 0 ||
        target.reservationDate.trim().isEmpty ||
        target.spaceId <= 0 ||
        target.timeId <= 0 ||
        target.timeOrdinal < 0 ||
        (target.venueSpaceGroupId != null && target.venueSpaceGroupId! <= 0)) {
      return null;
    }
    return CgyyReserveAction(
      venueSiteId: target.venueSiteId,
      reservationDate: target.reservationDate.trim(),
      spaceId: target.spaceId,
      timeId: target.timeId,
      venueSpaceGroupId: target.venueSpaceGroupId,
      timeOrdinal: target.timeOrdinal,
      eligibility: reservationEligibility,
    );
  }
}

extension CgyyDayInfoWriteX on CgyyDayInfo {
  /// 严格核对单日表内时间段、空间、坐标唯一性后返回可预约动作表。
  Map<String, CgyyReserveAction> eligibleActions({
    required bool writesEnabled,
  }) {
    if (!writesEnabled) return const <String, CgyyReserveAction>{};
    final timeSlotCounts = <int, int>{};
    for (final time in timeSlots) {
      timeSlotCounts[time.id] = (timeSlotCounts[time.id] ?? 0) + 1;
    }
    final spaceCounts = <({int spaceId, int venueSiteId, int? groupId}), int>{};
    final pairCounts = <({int spaceId, int timeId}), int>{};
    for (final space in spaces) {
      final spaceKey = (
        spaceId: space.spaceId,
        venueSiteId: space.venueSiteId,
        groupId: space.venueSpaceGroupId,
      );
      spaceCounts[spaceKey] = (spaceCounts[spaceKey] ?? 0) + 1;
      for (final slot in space.slots) {
        final pair = (spaceId: space.spaceId, timeId: slot.timeId);
        pairCounts[pair] = (pairCounts[pair] ?? 0) + 1;
      }
    }
    final eligible = <String, CgyyReserveAction>{};
    for (final space in spaces) {
      final spaceKey = (
        spaceId: space.spaceId,
        venueSiteId: space.venueSiteId,
        groupId: space.venueSpaceGroupId,
      );
      if (spaceCounts[spaceKey] != 1) continue;
      for (final slot in space.slots) {
        if (timeSlotCounts[slot.timeId] != 1) continue;
        if (pairCounts[(spaceId: space.spaceId, timeId: slot.timeId)] != 1) {
          continue;
        }
        final action = slot.reserveAction(writesEnabled: true);
        if (action == null ||
            action.venueSiteId != venueSiteId ||
            action.venueSiteId != space.venueSiteId ||
            action.reservationDate != reservationDate ||
            action.spaceId != space.spaceId ||
            action.timeId != slot.timeId ||
            action.venueSpaceGroupId != space.venueSpaceGroupId) {
          continue;
        }
        eligible[cgyyReserveActionKey(action)] = action;
      }
    }
    return eligible;
  }
}
