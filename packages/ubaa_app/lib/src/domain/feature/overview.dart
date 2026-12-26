import 'presentation.dart';

/// 只读结果的集合级统计，不从局部搜索或分页重新计算。
sealed class FeatureOverview {
  const FeatureOverview();
}

final class SpocTermOverview extends FeatureOverview {
  const SpocTermOverview({
    required this.termCode,
    this.termName,
    this.assignments = const [],
  });
  final List<({String assignmentId, String courseId, String title})>
  assignments;
  final String termCode;
  final String? termName;
}

/// 完整周课表的节次元数据，空周和本地筛选仍保留完整时间轴。
final class ScheduleWeekOverview extends FeatureOverview {
  const ScheduleWeekOverview({required this.code, required this.sectionTimes});
  final String code;
  final List<ScheduleSectionTime> sectionTimes;
}

/// 首页单日课表的确切日期与真实教学周，不持久化另一份课表。
final class HomeScheduleOverview extends FeatureOverview {
  const HomeScheduleOverview({required this.date, required this.week});
  final String date;
  final WeekPresentation week;
}
