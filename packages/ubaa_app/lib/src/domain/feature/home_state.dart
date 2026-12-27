import 'package:meta/meta.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show
        BridgeTodaySchedule,
        BykcChosenCourse,
        CgyyOrdersPage,
        ExamArrangement,
        JudgeAssignmentSummary,
        SigninClass,
        SpocAssignments,
        Week,
        YgdkOverview;

import '../store/read_result.dart';
import '../store/slot_state.dart';
import 'catalog.dart';
import 'home.dart';
import 'schedule/home.dart';

/// 首页已取得的内容与本轮更新状态。界面不拥有读取任务。
@immutable
final class HomeState {
  const HomeState({
    required this.now,
    required this.schedule,
    this.scheduleWeeks,
    this.spocAssignments,
    this.judgeSummaries,
    this.ygdk,
    this.bykcChosen,
    this.cgyyOrders,
    this.signinToday,
    this.exams,
    this.todos = const [],
    this.projected = false,
    this.hasCachedTodos = false,
    this.projectionFailure,
    this.busy = false,
    this.offline = false,
    this.refining = false,
    this.updatedAt,
  });

  final DateTime now;
  final HomeScheduleState schedule;
  final SlotState<ReadResult<List<Week>>>? scheduleWeeks;
  final SlotState<ReadResult<SpocAssignments>>? spocAssignments;
  final SlotState<ReadResult<List<JudgeAssignmentSummary>>>? judgeSummaries;
  final SlotState<ReadResult<YgdkOverview>>? ygdk;
  final SlotState<ReadResult<List<BykcChosenCourse>>>? bykcChosen;
  final SlotState<ReadResult<CgyyOrdersPage>>? cgyyOrders;
  final SlotState<ReadResult<List<SigninClass>>>? signinToday;
  final SlotState<ReadResult<ExamArrangement>>? exams;
  final List<HomeTodo> todos;

  /// 启动快照已提供待办列表，包括可直接展示的空列表。
  final bool hasCachedTodos;
  final bool projected, busy, refining, offline;
  final Object? projectionFailure;
  final DateTime? updatedAt;

  /// 首页各业务待办来源的强类型槽位映射（不包含课表本身）。
  Map<FeatureId, SlotState<ReadResult<dynamic>>> get sourceSlots => {
    if (spocAssignments case final slot?) FeatureId.spoc: slot,
    if (judgeSummaries case final slot?) FeatureId.judge: slot,
    if (ygdk case final slot?) FeatureId.ygdk: slot,
    if (bykcChosen case final slot?) FeatureId.bykc: slot,
    if (cgyyOrders case final slot?) FeatureId.cgyy: slot,
    if (signinToday case final slot?) FeatureId.signin: slot,
    if (exams case final slot?) FeatureId.exam: slot,
  };
}

@immutable
final class HomeScheduleState {
  const HomeScheduleState({
    required this.date,
    required this.slot,
    this.week,
    this.tomorrow = false,
    this.remote = false,
  });

  final String date;
  final SlotState<ReadResult<BridgeTodaySchedule>> slot;
  final Week? week;
  final bool tomorrow, remote;
  DateTime get day => homeParseDate(date)!;

  /// 跨日后昨天的课程已失效，等待今天的课表。没有读取任务的普通空槽位不显示骨架。
  bool get needsPlaceholder =>
      !slot.hasData && slot.issue == null && slot.stale ||
      slot.isBusy &&
          slot.data?.evidence == null &&
          slot.updatedAt == null &&
          (slot.data?.data.classes.isEmpty ?? true);
}
