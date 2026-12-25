import 'package:meta/meta.dart';

import '../common/error.dart';

/// 应用级会话阶段。
enum AppPhase { splash, checkingSession, login, loggingIn, home, signingOut }

/// 单个资源槽位的正交同步活动状态。
///
/// 仅 [initialLoading] 和 [userRefreshing] 会驱动界面转圈，
/// [silentRevalidating] 在后台静默刷新，不干扰现有内容展示。
enum SyncActivity { idle, initialLoading, silentRevalidating, userRefreshing }

/// 资源槽位的不可变正交状态模型。
@immutable
final class SlotState<T> {
  const SlotState({
    this.data,
    this.activity = SyncActivity.idle,
    this.issue,
    this.updatedAt,
    this.stale = false,
  });

  const SlotState.initial() : this();

  final T? data;
  final SyncActivity activity;
  final UiError? issue;
  final DateTime? updatedAt;
  final bool stale;

  bool get hasData => data != null;
  bool get isBusy => activity != SyncActivity.idle;
  bool get isInitialLoading =>
      activity == SyncActivity.initialLoading && data == null;
  bool get showsSpinner =>
      activity == SyncActivity.initialLoading ||
      activity == SyncActivity.userRefreshing;

  SlotState<T> copyWith({
    T? data,
    SyncActivity? activity,
    UiError? issue,
    bool clearIssue = false,
    DateTime? updatedAt,
    bool? stale,
  }) => SlotState<T>(
    data: data ?? this.data,
    activity: activity ?? this.activity,
    issue: clearIssue ? null : (issue ?? this.issue),
    updatedAt: updatedAt ?? this.updatedAt,
    stale: stale ?? this.stale,
  );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! SlotState<T>) return false;
    return activity == other.activity &&
        issue == other.issue &&
        updatedAt == other.updatedAt &&
        stale == other.stale &&
        _slotDataEquals(data, other.data);
  }

  @override
  int get hashCode =>
      Object.hash(_slotDataHashCode(data), activity, issue, updatedAt, stale);
}

bool _slotDataEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
  return a == b;
}

int _slotDataHashCode(Object? value) {
  if (value is List) return Object.hashAll(value);
  return value.hashCode;
}
