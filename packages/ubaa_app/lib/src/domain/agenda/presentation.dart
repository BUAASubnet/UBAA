import '../feature/query.dart';
import '../feature/read_navigation.dart';
import '../feature/catalog.dart';
import 'models.dart';
import 'school.dart';

DateTime campusDate(DateTime value) =>
    value.toUtc().add(const Duration(hours: 8));
String agendaDate(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';
const agendaWeekdays = ['一', '二', '三', '四', '五', '六', '日'];

AgendaTime agendaTime(DateTime value) => AgendaTime(
  rfc3339:
      '${agendaDate(value)}T${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}:${value.second.toString().padLeft(2, '0')}+08:00',
  timezone: 'Asia/Shanghai',
);
DateTime? agendaValue(AgendaTime? value) =>
    value == null ? null : campusDate(DateTime.parse(value.rfc3339));

/// 日历几何使用北京时间的年月日字段，领域时间仍由 Core 提供。
DateTime agendaDay(DateTime value) =>
    DateTime.utc(value.year, value.month, value.day);
DateTime? agendaStart(AgendaEntry entry) => entry.timing.from != null
    ? DateTime.tryParse('${entry.timing.from}T00:00:00Z')
    : agendaValue(entry.timing.start);
DateTime? agendaEnd(AgendaEntry entry) => entry.timing.to != null
    ? DateTime.tryParse('${entry.timing.to}T00:00:00Z')
    : agendaValue(entry.timing.end);

FeatureId agendaFeatureId(AgendaFeature feature) => switch (feature) {
  AgendaFeature.bykc => FeatureId.bykc,
  AgendaFeature.spoc => FeatureId.spoc,
  AgendaFeature.judge => FeatureId.judge,
  AgendaFeature.cgyy => FeatureId.cgyy,
  AgendaFeature.signin => FeatureId.signin,
  AgendaFeature.exam => FeatureId.exam,
  AgendaFeature.ygdk => FeatureId.ygdk,
  AgendaFeature.schedule => FeatureId.schedule,
};

FeatureReadNavigation agendaNavigation(AgendaNavigation n) {
  final query = switch (n.feature) {
    AgendaFeature.schedule => FeatureQuery(
      view: FeatureQueryView.summary,
      term: n.term,
      week: n.week,
    ),
    AgendaFeature.bykc when n.bykcCourseId == null => const FeatureQuery(
      view: FeatureQueryView.bykcChosenCourses,
    ),
    AgendaFeature.bykc => FeatureQuery(
      view: FeatureQueryView.bykcDetail,
      courseId: '${n.bykcCourseId}',
    ),
    AgendaFeature.spoc => FeatureQuery(
      view: FeatureQueryView.spocDetail,
      assignmentId: n.assignmentId,
    ),
    AgendaFeature.judge => FeatureQuery(
      view: FeatureQueryView.judgeDetail,
      courseId: n.courseId,
      assignmentId: n.assignmentId,
    ),
    AgendaFeature.exam => FeatureQuery(
      view: FeatureQueryView.examArranged,
      term: n.term?.isEmpty == true ? null : n.term,
    ),
    AgendaFeature.signin => const FeatureQuery(
      view: FeatureQueryView.signinPending,
    ),
    AgendaFeature.cgyy => const FeatureQuery(view: FeatureQueryView.cgyyOrders),
    AgendaFeature.ygdk => const FeatureQuery(),
  };
  return FeatureReadNavigation(
    feature: agendaFeatureId(n.feature),
    query: query,
  );
}

/// 最近一次成功向学校确认的时间：内容未变化时核验时间不前进，但确认已完成。
int agendaCheckedAt(Iterable<AgendaObservation> observations) => observations
    .map(
      (o) => o.lastAttemptSucceeded && o.lastAttemptAt > o.lastVerifiedAt
          ? o.lastAttemptAt
          : o.lastVerifiedAt,
    )
    .reduce((a, b) => a > b ? a : b);
