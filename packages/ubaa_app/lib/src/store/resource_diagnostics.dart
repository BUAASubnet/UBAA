import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/platform.dart';

import '../controller/error_mapper.dart';
import '../bridge/bridge_exceptions.dart';
import 'resource_keys.dart';

typedef SlotFailure = UiError Function(Object, StackTrace, Duration?, bool);

/// 仅按资源类型归类，不记录动态键中的课程、日期或业务标识。
SlotFailure resourceFailure(LocalDiagnostics log, Object key) {
  final target = _target(key);
  return (error, stack, elapsed, background) {
    final issue = switch (error) {
      UiError e => e,
      BackendException e => UbaaErrorMapper.fromException(
        e,
        feature: target is FeatureId ? target : null,
      ),
      _ => UbaaErrorMapper.fromObject(error),
    };
    if (error is BackendException && error.clientDisposed) return issue;
    return log.record(
      operation: target is DiagnosticOperation
          ? target
          : DiagnosticOperation.read,
      error: issue,
      cause: error is BackendException ? error.cacheFailure ?? issue : error,
      stackTrace: stack,
      feature: target is FeatureId ? target : null,
      latency: elapsed,
      background: background,
    );
  };
}

Enum _target(Object key) => switch (key) {
  CoreSlotId id => _core(id),
  DynamicResourceKey key => _dynamic(key),
  _ => throw ArgumentError(),
};

String? resourceFeature(Object key) => switch (_target(key)) {
  FeatureId feature => feature.wireName,
  DiagnosticOperation op
      when op == DiagnosticOperation.homeTodos ||
          op == DiagnosticOperation.courseHub =>
    null,
  DiagnosticOperation op => op.serviceFeature,
  _ => null,
};

Enum _core(CoreSlotId id) => switch (id) {
  CoreSlotId.scheduleToday ||
  CoreSlotId.scheduleWeek ||
  CoreSlotId.scheduleWeeks ||
  CoreSlotId.scheduleTerms ||
  CoreSlotId.importedSchedule => FeatureId.schedule,
  CoreSlotId.exams || CoreSlotId.examTerms => FeatureId.exam,
  CoreSlotId.grades => FeatureId.grades,
  CoreSlotId.spocAssignments || CoreSlotId.spocCourses => FeatureId.spoc,
  CoreSlotId.judgeSummaries => FeatureId.judge,
  CoreSlotId.evaluation => FeatureId.evaluation,
  CoreSlotId.ygdk => FeatureId.ygdk,
  CoreSlotId.bykcChosen => FeatureId.bykc,
  CoreSlotId.cgyyOrders => FeatureId.cgyy,
  CoreSlotId.signinToday => FeatureId.signin,
  CoreSlotId.homeTodos => DiagnosticOperation.homeTodos,
  CoreSlotId.courseHub => DiagnosticOperation.courseHub,
  CoreSlotId.campusProfile ||
  CoreSlotId.portalIdentity => DiagnosticOperation.portalIdentity,
  CoreSlotId.campusMetrics => DiagnosticOperation.portalMetrics,
  CoreSlotId.networkUsage => DiagnosticOperation.networkUsage,
};

Enum _dynamic(DynamicResourceKey key) => switch (key) {
  CgyyKey(:final hangzhou) =>
    hangzhou ? FeatureId.hangzhouCgyy : FeatureId.cgyy,
  LibbookKey() => FeatureId.libbook,
  BykcKey() => FeatureId.bykc,
  ClassroomsKey() || ClassroomDetailKey() => FeatureId.classroom,
  ScheduleWeekKey() || ScheduleWeeksKey() => FeatureId.schedule,
  ExamArrangementKey() => FeatureId.exam,
  GradesTermKey() || GradesOverviewKey() => FeatureId.grades,
  SpocDetailKey() => FeatureId.spoc,
  JudgeDetailKey() || JudgeSummariesKey() => FeatureId.judge,
  YgdkRecordsKey() => FeatureId.ygdk,
  SigninAttendanceCoursesKey() ||
  SigninCourseAttendanceKey() => FeatureId.signin,
  LibraryLoansKey() => DiagnosticOperation.libraryLoans,
  RepairListKey() => DiagnosticOperation.repairList,
  DormitoryKey() => DiagnosticOperation.dormitoryRead,
  HealthCloudKey() => DiagnosticOperation.healthCloudRead,
  IhomeConfigKey() => DiagnosticOperation.ihomeConfig,
};

/// 部分成功的响应继续展示可用数据，只给失败部分补上编号。
T diagnosePartial<T>(
  T value,
  SlotFailure? record,
  Duration elapsed,
  bool background,
) {
  if (record == null) return value;
  UiError attach(UiError error) =>
      record(error, StackTrace.current, elapsed, background);
  CampusMetric<V>? metric<V>(CampusMetric<V>? item) {
    if (item is! CampusMetricFailure<V> || item.error == null) return item;
    return CampusMetricFailure<V>(
      item.message,
      fetchedAt: item.fetchedAt,
      error: attach(item.error!),
    );
  }

  if (value is ReadMetadata) {
    final error = value.partialError;
    return error == null ? value : value.withPartialError(attach(error)) as T;
  }
  if (value is CampusMetrics) {
    return CampusMetrics(
          networkBalance: metric(value.networkBalance),
          cardBalance: metric(value.cardBalance),
          unreadMail: metric(value.unreadMail),
          borrowedBooks: metric(value.borrowedBooks),
          cloudStorageRemaining: metric(value.cloudStorageRemaining),
        )
        as T;
  }
  return value;
}
