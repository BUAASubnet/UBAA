import 'package:meta/meta.dart';

import 'models.dart';

/// Core 对当前目标写入资格的封闭判定。
///
/// [unknown] 与 action 缺失都必须在消费端按拒绝处理，不得由
/// 展示文案或其它可选字段推测。
enum ActionEligibility { allowed, denied, unknown }

/// 详情中可被界面精确消费的 typed 写入能力。
@immutable
abstract class FeatureAction {
  const FeatureAction();

  WriteOperation get operation;
  ActionEligibility get eligibility;
}

final class SpocSubmitAction extends FeatureAction {
  const SpocSubmitAction({
    required this.assignmentId,
    required this.courseId,
    required this.allowedExtensions,
    this.maxSubmissions,
    this.dueTime,
    this.lateSubmissionDeadline,
  });
  final String assignmentId, courseId;
  final List<String> allowedExtensions;
  final int? maxSubmissions;
  final String? dueTime, lateSubmissionDeadline;
  @override
  WriteOperation get operation => WriteOperation.spocSubmitAssignment;
  @override
  ActionEligibility get eligibility => ActionEligibility.allowed;
}

/// 一门课程的 Core 已核对评教能力。
///
/// 只有 [eligibility] 为 [ActionEligibility.allowed] 且 [target] 完整时，
/// UI 才能把目标交给 prepare；拒绝和未知状态不得由展示文案补齐。
@immutable
class EvaluationSubmitAction extends FeatureAction {
  const EvaluationSubmitAction({
    required this.eligibility,
    required this.target,
  });

  @override
  final ActionEligibility eligibility;

  final EvaluationSubmitTarget? target;

  bool get hasCanonicalTarget =>
      eligibility == ActionEligibility.allowed &&
      target != null &&
      target!.hasRequiredIdentity;

  @override
  WriteOperation get operation => WriteOperation.evaluationSubmitCourses;
}

/// 单门博雅课程的选课能力。
@immutable
class BykcSelectAction extends FeatureAction {
  const BykcSelectAction({required this.courseId, required this.eligibility});

  final int courseId;

  @override
  final ActionEligibility eligibility;

  @override
  WriteOperation get operation => WriteOperation.bykcSelectCourse;
}

/// 单门博雅课程的退选能力。
@immutable
class BykcDeselectAction extends FeatureAction {
  const BykcDeselectAction({required this.courseId, required this.eligibility});

  /// Core 写入合同使用的课程本体标识，不是已选记录标识。
  final int courseId;

  @override
  final ActionEligibility eligibility;

  @override
  WriteOperation get operation => WriteOperation.bykcDeselectCourse;
}

/// 博雅课程签到动作的封闭类型。
enum BykcSignKind {
  signIn(1),
  signOut(2);

  const BykcSignKind(this.signType);

  /// Core 写入合同中的签到类型：`1` 为签到，`2` 为签退。
  final int signType;
}

/// 单门已选博雅课程的签到或签退能力。
@immutable
class BykcSignAction extends FeatureAction {
  const BykcSignAction({
    required this.courseId,
    required this.kind,
    required this.eligibility,
    required this.requiresCoordinates,
  });

  /// Core 写入合同使用的课程本体标识，不是已选记录标识。
  final int courseId;

  final BykcSignKind kind;

  /// 签到点缺失、为空或配置不完整时，Core 需要外部坐标，应用不提供。
  final bool requiresCoordinates;

  /// 时间和状态允许时仍保留动作展示，能否办理还取决于课程标识和签到点。
  bool get canSubmit =>
      courseId > 0 &&
      eligibility == ActionEligibility.allowed &&
      !requiresCoordinates;

  int get signType => kind.signType;

  @override
  final ActionEligibility eligibility;

  @override
  WriteOperation get operation => WriteOperation.bykcSignCourse;
}

/// 已弃用：2026-11-26 学校拒绝该接口，签到统一为二维码。
/// 见 `docs/protocol/parity/signin.md` 的 2026-11-26 记录。
@immutable
class SigninPerformAction extends FeatureAction {
  const SigninPerformAction({
    required this.scheduleId,
    required this.eligibility,
  });

  /// Core 从今日课程响应核对出的课程安排标识。
  final String scheduleId;

  @override
  final ActionEligibility eligibility;

  @override
  WriteOperation get operation => WriteOperation.signinPerform;
}

/// 单个图书馆座位的 Core 已核对预约目标。
///
/// 六个目标字段由读取查询上下文和 Bridge 的 typed 座位目标共同组成；消费端不得
/// 从 `FeatureDetail.fields` 的展示文案重建这些值。
@immutable
class LibbookReserveAction extends FeatureAction {
  const LibbookReserveAction({
    required this.areaId,
    required this.seatId,
    required this.day,
    required this.segment,
    required this.startTime,
    required this.endTime,
    required this.eligibility,
  });

  final String areaId;
  final String seatId;
  final String day;
  final String segment;
  final String startTime;
  final String endTime;

  @override
  final ActionEligibility eligibility;

  @override
  WriteOperation get operation => WriteOperation.libbookReserve;
}

/// 单个研讨室时段的 Core 已核对预约目标。
///
/// [timeOrdinal] 是时段在当次 fresh day-info 中的顺序，只用于校验
/// 两个选择是否相邻；最终上游表单不携带该字段。
@immutable
class CgyyReserveAction extends FeatureAction {
  const CgyyReserveAction({
    required this.venueSiteId,
    required this.reservationDate,
    required this.spaceId,
    required this.timeId,
    required this.venueSpaceGroupId,
    required this.timeOrdinal,
    required this.eligibility,
  });

  final int venueSiteId;
  final String reservationDate;
  final int spaceId;
  final int timeId;
  final int? venueSpaceGroupId;
  final int timeOrdinal;

  /// 与页面选择规则共用：北京只可再选相邻一段，杭州允许同一房间的不连续时段。
  static const hangzhouLimit = 48;
  bool canAppendTo(List<CgyyReserveAction> selected, {required bool hangzhou}) {
    if (selected.isEmpty) return true;
    if (!selected.every(sameReservationTarget)) return false;
    return hangzhou
        ? selected.length < hangzhouLimit
        : selected.length == 1 &&
              (selected.single.timeOrdinal - timeOrdinal).abs() == 1;
  }

  /// 两个时段必须属于同一站点、日期、空间及空间组。
  bool sameReservationTarget(CgyyReserveAction other) =>
      venueSiteId == other.venueSiteId &&
      reservationDate.trim() == other.reservationDate.trim() &&
      spaceId == other.spaceId &&
      venueSpaceGroupId == other.venueSpaceGroupId;

  @override
  final ActionEligibility eligibility;

  @override
  WriteOperation get operation => WriteOperation.cgyySubmitReservation;
}

/// Core 给出的北京研讨室订单状态。审批环节的原始代码仅用于展示。
enum CgyyOrderState { established, pending, rejected, cancelled, unknown }

/// 单条研讨室订单的 typed 取消能力。
///
/// 只有
/// [eligibility] 为 [ActionEligibility.allowed] 时 Core 才会给出
/// canonical [targetOrderId]，只有 strict 已取消时才给出
/// [cancelledTargetOrderId]。界面和 App 层不得从展示值重建证明。
@immutable
class CgyyCancelAction extends FeatureAction {
  const CgyyCancelAction({
    required this.orderId,
    required this.state,
    required this.targetOrderId,
    this.cancelledTargetOrderId,
    required this.eligibility,
  });

  final int orderId;
  final CgyyOrderState state;
  final int? targetOrderId;

  /// Core 仅在 strict 正整数身份且 strict 已取消状态同时成立时提供。
  final int? cancelledTargetOrderId;

  @override
  final ActionEligibility eligibility;

  /// 是否携带可直接交给写入边界的 canonical 正整数目标。
  bool get hasCanonicalTarget =>
      eligibility == ActionEligibility.allowed &&
      orderId > 0 &&
      targetOrderId == orderId;

  /// 当前 action 是否构成指定订单已经取消的 strict 只读证明。
  bool confirmsCancellationOf(int expectedOrderId) =>
      expectedOrderId > 0 &&
      orderId == expectedOrderId &&
      state == CgyyOrderState.cancelled &&
      eligibility == ActionEligibility.denied &&
      targetOrderId == null &&
      cancelledTargetOrderId == expectedOrderId;

  @override
  WriteOperation get operation => WriteOperation.cgyyCancelOrder;
}

/// 单个阳光打卡项目的 Core 已核对提交目标。
///
/// 分类和项目标识必须同时为正整数，且 [eligibility] 必须为
/// [ActionEligibility.allowed]，才能进入 prepare。展示文案不得补齐或
/// 覆盖任一目标字段。
@immutable
class YgdkSubmitAction extends FeatureAction {
  const YgdkSubmitAction({
    required this.classifyId,
    required this.itemId,
    required this.eligibility,
  });

  final int classifyId;
  final int itemId;

  @override
  final ActionEligibility eligibility;

  bool get hasCanonicalTarget =>
      eligibility == ActionEligibility.allowed && classifyId > 0 && itemId > 0;

  @override
  WriteOperation get operation => WriteOperation.ygdkSubmit;
}

/// 单条图书馆预约记录的 Core 已核对取消目标。
///
/// [page] 与 [limit] 只限定 prepare、commit 和写后刷新使用的同一预约页；
/// 最终上游取消正文仍只包含 [bookingId]。
@immutable
class LibbookCancelAction extends FeatureAction {
  const LibbookCancelAction({
    required this.bookingId,
    required this.page,
    required this.limit,
    required this.eligibility,
  });

  final String bookingId;
  final int page;
  final int limit;

  @override
  final ActionEligibility eligibility;

  @override
  WriteOperation get operation => WriteOperation.libbookCancelBooking;
}

/// 杭州空间预约订单的取消能力；[orderId] 来自“我的预约”读取结果，
/// 场馆订单号只在 Core 内按 id 解析。
@immutable
class HangzhouCgyyCancelAction extends FeatureAction {
  const HangzhouCgyyCancelAction({
    required this.orderId,
    required this.eligibility,
  });

  final int orderId;

  @override
  final ActionEligibility eligibility;

  bool get isUsable => eligibility == ActionEligibility.allowed && orderId > 0;

  @override
  WriteOperation get operation => WriteOperation.hangzhouCgyyCancelOrder;
}
