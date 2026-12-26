import 'package:meta/meta.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart'
    show SpocAssignments, YgdkOverview;
import '../store/read_result.dart';
import '../store/slot_state.dart';
import 'catalog.dart';
import 'home.dart';
import 'result.dart';
import 'schedule/home.dart';

/// 首页已取得的内容与本轮更新状态。界面不拥有读取任务。
@immutable
final class HomeState {
  HomeState({
    required this.now,
    required Map<FeatureId, FeatureSnapshot> sources,
    required this.schedule,
    this.week,
    this.spocAssignments,
    this.ygdk,
    this.todos = const [],
    this.projected = false,
    this.hasCachedTodos = false,
    this.projectionFailure,
    this.busy = false,
    this.offline = false,
    this.refining = false,
    this.updatedAt,
  }) : sources = Map.unmodifiable(sources);
  final DateTime now;
  final Map<FeatureId, FeatureSnapshot> sources;
  final HomeScheduleState schedule;
  final FeatureResult? week;
  final SlotState<ReadResult<SpocAssignments>>? spocAssignments;
  final SlotState<ReadResult<YgdkOverview>>? ygdk;
  final List<HomeTodo> todos;

  /// 启动快照已提供待办列表，包括可直接展示的空列表。
  final bool hasCachedTodos;
  final bool projected, busy, refining, offline;
  final Object? projectionFailure;
  final DateTime? updatedAt;
}

@immutable
final class HomeScheduleState {
  const HomeScheduleState({
    required this.date,
    required this.snapshot,
    this.tomorrow = false,
    this.remote = false,
  });
  final String date;
  final FeatureSnapshot snapshot;
  final bool tomorrow, remote;
  DateTime get day => homeParseDate(date)!;
}
