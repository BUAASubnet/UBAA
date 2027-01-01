import 'package:meta/meta.dart';
import 'package:ubaa_app/domain.dart' show RepairKind;

/// 资源存储介质分类，与 Rust Repository 双模式严格对齐。
enum ResourceBacking { sqliteBacked, memoryOnly }

sealed class FeatureTarget {
  const FeatureTarget();
}

/// 常驻核心槽位标识。
enum CoreSlotId implements FeatureTarget {
  scheduleToday,
  scheduleWeek,
  scheduleWeeks,
  scheduleTerms,
  homeTodos,
  spocAssignments,
  judgeSummaries,
  courseHub,
  campusProfile,
  campusMetrics,
  evaluation,
  ygdk,
  bykcChosen,
  cgyyOrders,
  signinToday,
  exams,
  grades,
  spocCourses,
  examTerms,
  portalIdentity,
  networkUsage,
  importedSchedule,
}

extension CoreSlotPolicy on CoreSlotId {
  ResourceBacking get backing => this == CoreSlotId.spocCourses
      ? ResourceBacking.memoryOnly
      : ResourceBacking.sqliteBacked;

  Duration get staleTime => switch (this) {
    CoreSlotId.scheduleToday ||
    CoreSlotId.scheduleWeek ||
    CoreSlotId.homeTodos ||
    CoreSlotId.spocAssignments ||
    CoreSlotId.judgeSummaries ||
    CoreSlotId.courseHub ||
    CoreSlotId.ygdk ||
    CoreSlotId.bykcChosen ||
    CoreSlotId.cgyyOrders ||
    CoreSlotId.signinToday => const Duration(minutes: 4),
    CoreSlotId.scheduleWeeks ||
    CoreSlotId.campusMetrics ||
    CoreSlotId.networkUsage => const Duration(minutes: 5),
    CoreSlotId.evaluation ||
    CoreSlotId.spocCourses => const Duration(minutes: 15),
    CoreSlotId.scheduleTerms ||
    CoreSlotId.examTerms ||
    CoreSlotId.campusProfile ||
    CoreSlotId.portalIdentity ||
    CoreSlotId.exams ||
    CoreSlotId.grades => const Duration(minutes: 30),
    CoreSlotId.importedSchedule => const Duration(hours: 4),
  };
}

/// 按引用计数管理的动态槽位键（无订阅者 60s 后回收并取消在途请求）。
@immutable
sealed class DynamicResourceKey extends FeatureTarget {
  const DynamicResourceKey();

  ResourceBacking get backing => ResourceBacking.memoryOnly;
  Duration get staleTime => const Duration(minutes: 4);

  /// 收到 `ResourceUpdated` 或写失效事件时是否自动在线重刷可见槽位；
  /// 自驱读扫描器与由页面分页流控接管的动态槽位设为 `false`，防止自激重扫与乱序重拉。
  bool get autoRefreshOnEvent => true;

  /// 打开页面时先显示本地数据，再静默核对。课表在有效期内直接使用缓存。
  bool get revalidatePersistedOnOpen => true;
}

sealed class CgyyKey extends DynamicResourceKey {
  const CgyyKey();
  bool get hangzhou;
}

final class CgyyDayKey extends CgyyKey {
  const CgyyDayKey({
    required this.siteId,
    required this.date,
    this.hangzhou = false,
  });

  final int siteId;
  final String date;
  @override
  final bool hangzhou;

  @override
  bool operator ==(Object other) =>
      other is CgyyDayKey &&
      other.siteId == siteId &&
      other.date == date &&
      other.hangzhou == hangzhou;

  @override
  int get hashCode => Object.hash(CgyyDayKey, siteId, date, hangzhou);
}

final class CgyyOrderDetailKey extends CgyyKey {
  const CgyyOrderDetailKey(this.orderId);

  @override
  bool get hangzhou => false;

  final int orderId;

  @override
  ResourceBacking get backing => ResourceBacking.sqliteBacked;

  @override
  bool operator ==(Object other) =>
      other is CgyyOrderDetailKey && other.orderId == orderId;

  @override
  int get hashCode => Object.hash(CgyyOrderDetailKey, orderId);
}

final class CgyyOrdersKey extends CgyyKey {
  const CgyyOrdersKey({this.page = 0, this.size = 20, this.hangzhou = false});

  final int page;
  final int size;
  @override
  final bool hangzhou;

  @override
  ResourceBacking get backing => ResourceBacking.sqliteBacked;

  @override
  bool operator ==(Object other) =>
      other is CgyyOrdersKey &&
      other.page == page &&
      other.size == size &&
      other.hangzhou == hangzhou;

  @override
  int get hashCode => Object.hash(CgyyOrdersKey, page, size, hangzhou);
}

sealed class LibbookKey extends DynamicResourceKey {
  const LibbookKey();
}

final class LibbookLibrariesKey extends LibbookKey {
  const LibbookLibrariesKey(this.day);

  final String day;

  @override
  bool operator ==(Object other) =>
      other is LibbookLibrariesKey && other.day == day;

  @override
  int get hashCode => Object.hash(LibbookLibrariesKey, day);
}

final class LibbookAreasKey extends LibbookKey {
  const LibbookAreasKey({
    required this.premisesId,
    this.storeyId,
    required this.day,
  });

  final String premisesId;
  final String? storeyId;
  final String day;

  @override
  bool operator ==(Object other) =>
      other is LibbookAreasKey &&
      other.premisesId == premisesId &&
      other.storeyId == storeyId &&
      other.day == day;

  @override
  int get hashCode => Object.hash(LibbookAreasKey, premisesId, storeyId, day);
}

final class LibbookAreaDetailKey extends LibbookKey {
  const LibbookAreaDetailKey(this.areaId);

  final String areaId;

  @override
  bool operator ==(Object other) =>
      other is LibbookAreaDetailKey && other.areaId == areaId;

  @override
  int get hashCode => Object.hash(LibbookAreaDetailKey, areaId);
}

final class LibbookSeatsKey extends LibbookKey {
  const LibbookSeatsKey({
    required this.areaId,
    required this.day,
    required this.segment,
    required this.startTime,
    required this.endTime,
  });

  final String areaId;
  final String day;
  final String segment;
  final String startTime;
  final String endTime;

  @override
  bool operator ==(Object other) =>
      other is LibbookSeatsKey &&
      other.areaId == areaId &&
      other.day == day &&
      other.segment == segment &&
      other.startTime == startTime &&
      other.endTime == endTime;

  @override
  int get hashCode =>
      Object.hash(LibbookSeatsKey, areaId, day, segment, startTime, endTime);
}

final class LibbookBookingsKey extends LibbookKey {
  @override
  bool get autoRefreshOnEvent => false;

  @override
  ResourceBacking get backing => ResourceBacking.sqliteBacked;
  const LibbookBookingsKey({this.page = 1, this.limit = 20});

  final int page;
  final int limit;

  @override
  bool operator ==(Object other) =>
      other is LibbookBookingsKey && other.page == page && other.limit == limit;

  @override
  int get hashCode => Object.hash(LibbookBookingsKey, page, limit);
}

sealed class BykcKey extends DynamicResourceKey {
  const BykcKey();
}

final class BykcCoursesKey extends BykcKey {
  const BykcCoursesKey({this.page = 1, this.size = 8, this.all = false});

  final int page;
  final int size;
  final bool all;

  @override
  bool get autoRefreshOnEvent => false;

  @override
  bool operator ==(Object other) =>
      other is BykcCoursesKey &&
      other.page == page &&
      other.size == size &&
      other.all == all;

  @override
  int get hashCode => Object.hash(BykcCoursesKey, page, size, all);
}

final class BykcCourseDetailKey extends BykcKey {
  const BykcCourseDetailKey({required this.courseId, this.full = false});

  final int courseId;
  final bool full;

  @override
  bool get autoRefreshOnEvent => false;

  @override
  bool operator ==(Object other) =>
      other is BykcCourseDetailKey &&
      other.courseId == courseId &&
      other.full == full;

  @override
  int get hashCode => Object.hash(BykcCourseDetailKey, courseId, full);
}

final class ClassroomsKey extends DynamicResourceKey {
  const ClassroomsKey({required this.campus, required this.date});

  final int campus;
  final String date;

  @override
  bool operator ==(Object other) =>
      other is ClassroomsKey && other.campus == campus && other.date == date;

  @override
  int get hashCode => Object.hash(ClassroomsKey, campus, date);
}

final class ClassroomDetailKey extends DynamicResourceKey {
  const ClassroomDetailKey({
    required this.campus,
    required this.floorId,
    required this.roomId,
    required this.date,
  });

  final int campus;
  final String floorId;
  final String roomId;
  final String date;

  @override
  bool get autoRefreshOnEvent => false;

  @override
  bool operator ==(Object other) =>
      other is ClassroomDetailKey &&
      other.campus == campus &&
      other.floorId == floorId &&
      other.roomId == roomId &&
      other.date == date;

  @override
  int get hashCode =>
      Object.hash(ClassroomDetailKey, campus, floorId, roomId, date);
}

final class ScheduleWeekKey extends DynamicResourceKey {
  @override
  bool get revalidatePersistedOnOpen => false;

  const ScheduleWeekKey({required this.term, required this.week});

  final String term;
  final int week;

  @override
  ResourceBacking get backing => ResourceBacking.sqliteBacked;

  @override
  Duration get staleTime => const Duration(hours: 4);

  @override
  bool operator ==(Object other) =>
      other is ScheduleWeekKey && other.term == term && other.week == week;

  @override
  int get hashCode => Object.hash(ScheduleWeekKey, term, week);
}

final class ScheduleWeeksKey extends DynamicResourceKey {
  @override
  bool get revalidatePersistedOnOpen => false;

  const ScheduleWeeksKey(this.term);

  final String term;

  @override
  ResourceBacking get backing => ResourceBacking.sqliteBacked;

  @override
  Duration get staleTime => const Duration(hours: 4);

  @override
  bool operator ==(Object other) =>
      other is ScheduleWeeksKey && other.term == term;

  @override
  int get hashCode => Object.hash(ScheduleWeeksKey, term);
}

final class ExamArrangementKey extends DynamicResourceKey {
  const ExamArrangementKey(this.term);

  final String term;

  @override
  ResourceBacking get backing => ResourceBacking.sqliteBacked;

  @override
  Duration get staleTime => const Duration(minutes: 30);

  @override
  bool operator ==(Object other) =>
      other is ExamArrangementKey && other.term == term;

  @override
  int get hashCode => Object.hash(ExamArrangementKey, term);
}

final class GradesTermKey extends DynamicResourceKey {
  const GradesTermKey(this.term);

  final String term;

  @override
  ResourceBacking get backing => ResourceBacking.sqliteBacked;

  @override
  Duration get staleTime => const Duration(minutes: 30);

  @override
  bool operator ==(Object other) =>
      other is GradesTermKey && other.term == term;

  @override
  int get hashCode => Object.hash(GradesTermKey, term);
}

final class SpocDetailKey extends DynamicResourceKey {
  const SpocDetailKey(this.assignmentId);

  final String assignmentId;

  @override
  ResourceBacking get backing => ResourceBacking.sqliteBacked;

  @override
  bool get autoRefreshOnEvent => false;

  @override
  bool operator ==(Object other) =>
      other is SpocDetailKey && other.assignmentId == assignmentId;

  @override
  int get hashCode => Object.hash(SpocDetailKey, assignmentId);
}

final class JudgeDetailKey extends DynamicResourceKey {
  const JudgeDetailKey({required this.courseId, required this.assignmentId});

  final String courseId;
  final String assignmentId;

  @override
  ResourceBacking get backing => ResourceBacking.sqliteBacked;

  @override
  bool get autoRefreshOnEvent => false;

  @override
  bool operator ==(Object other) =>
      other is JudgeDetailKey &&
      other.courseId == courseId &&
      other.assignmentId == assignmentId;

  @override
  int get hashCode => Object.hash(JudgeDetailKey, courseId, assignmentId);
}

final class YgdkRecordsKey extends DynamicResourceKey {
  @override
  bool get autoRefreshOnEvent => false;

  const YgdkRecordsKey({this.classifyId, this.page = 1, this.size = 20});

  final int? classifyId;
  final int page;
  final int size;

  @override
  bool operator ==(Object other) =>
      other is YgdkRecordsKey &&
      other.classifyId == classifyId &&
      other.page == page &&
      other.size == size;

  @override
  int get hashCode => Object.hash(YgdkRecordsKey, classifyId, page, size);
}

final class LibraryLoansKey extends DynamicResourceKey {
  @override
  ResourceBacking get backing => ResourceBacking.sqliteBacked;
  const LibraryLoansKey();

  @override
  bool get autoRefreshOnEvent => false;

  @override
  bool operator ==(Object other) => other is LibraryLoansKey;

  @override
  int get hashCode => (LibraryLoansKey).hashCode;
}

final class CgyySitesKey extends CgyyKey {
  const CgyySitesKey({this.hangzhou = false});

  @override
  final bool hangzhou;

  @override
  bool operator ==(Object other) =>
      other is CgyySitesKey && other.hangzhou == hangzhou;

  @override
  int get hashCode => Object.hash(CgyySitesKey, hangzhou);
}

final class BykcStatisticsKey extends BykcKey {
  const BykcStatisticsKey();

  @override
  bool operator ==(Object other) => other is BykcStatisticsKey;

  @override
  int get hashCode => (BykcStatisticsKey).hashCode;
}

final class BykcProfileKey extends BykcKey {
  const BykcProfileKey();

  @override
  bool operator ==(Object other) => other is BykcProfileKey;

  @override
  int get hashCode => (BykcProfileKey).hashCode;
}

final class BykcChosenDetailKey extends BykcKey {
  const BykcChosenDetailKey(this.courseId);

  final int courseId;

  @override
  bool get autoRefreshOnEvent => false;

  @override
  bool operator ==(Object other) =>
      other is BykcChosenDetailKey && other.courseId == courseId;

  @override
  int get hashCode => Object.hash(BykcChosenDetailKey, courseId);
}

final class JudgeSummariesKey extends DynamicResourceKey {
  const JudgeSummariesKey({required this.includeExpired});

  final bool includeExpired;

  @override
  ResourceBacking get backing => ResourceBacking.sqliteBacked;

  @override
  bool get autoRefreshOnEvent => false;

  @override
  bool operator ==(Object other) =>
      other is JudgeSummariesKey && other.includeExpired == includeExpired;

  @override
  int get hashCode => Object.hash(JudgeSummariesKey, includeExpired);
}

final class GradesOverviewKey extends DynamicResourceKey {
  const GradesOverviewKey();

  @override
  ResourceBacking get backing => ResourceBacking.sqliteBacked;

  @override
  Duration get staleTime => const Duration(minutes: 30);

  @override
  bool operator ==(Object other) => other is GradesOverviewKey;

  @override
  int get hashCode => (GradesOverviewKey).hashCode;
}

final class SigninAttendanceCoursesKey extends DynamicResourceKey {
  const SigninAttendanceCoursesKey({this.termCode});

  final String? termCode;

  @override
  bool get autoRefreshOnEvent => false;

  @override
  bool operator ==(Object other) =>
      other is SigninAttendanceCoursesKey && other.termCode == termCode;

  @override
  int get hashCode => Object.hash(SigninAttendanceCoursesKey, termCode);
}

final class SigninCourseAttendanceKey extends DynamicResourceKey {
  const SigninCourseAttendanceKey(this.courseId);

  final String courseId;

  @override
  bool operator ==(Object other) =>
      other is SigninCourseAttendanceKey && other.courseId == courseId;

  @override
  int get hashCode => Object.hash(SigninCourseAttendanceKey, courseId);
}

final class RepairListKey extends DynamicResourceKey {
  const RepairListKey({
    required this.kind,
    required this.start,
    required this.end,
  });

  final RepairKind kind;
  final String start;
  final String end;

  @override
  bool get autoRefreshOnEvent => false;

  @override
  bool operator ==(Object other) =>
      other is RepairListKey &&
      other.kind == kind &&
      other.start == start &&
      other.end == end;

  @override
  int get hashCode => Object.hash(RepairListKey, kind, start, end);
}

final class DormitoryKey extends DynamicResourceKey {
  const DormitoryKey();

  @override
  Duration get staleTime => const Duration(minutes: 5);

  @override
  bool get autoRefreshOnEvent => false;

  @override
  bool operator ==(Object other) => other is DormitoryKey;

  @override
  int get hashCode => (DormitoryKey).hashCode;
}

final class HealthCloudKey extends DynamicResourceKey {
  const HealthCloudKey({this.year});

  final String? year;

  @override
  Duration get staleTime => const Duration(minutes: 30);

  @override
  bool get autoRefreshOnEvent => false;

  @override
  bool operator ==(Object other) =>
      other is HealthCloudKey && other.year == year;

  @override
  int get hashCode => Object.hash(HealthCloudKey, year);
}

final class IhomeConfigKey extends DynamicResourceKey {
  const IhomeConfigKey();

  @override
  Duration get staleTime => const Duration(minutes: 10);

  @override
  bool get autoRefreshOnEvent => false;

  @override
  bool operator ==(Object other) => other is IhomeConfigKey;

  @override
  int get hashCode => (IhomeConfigKey).hashCode;
}
