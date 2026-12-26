import '../../agenda/school.dart';
import '../../models.dart';
import '../spoc_files.dart';

enum CourseHubSource {
  schedule,
  spocCourses,
  spocAssignments,
  judgeAssignments,
  exams,
  grades,
}

enum CourseHubSourceState {
  ready,
  partial,
  loading,
  failed,
  notLoaded,
  notApplicable,
}

final class CourseHubSourceStatus {
  const CourseHubSourceStatus(this.state, [this.error]);
  final CourseHubSourceState state;
  final UiError? error;
}

final class CourseHubWeek {
  const CourseHubWeek({
    required this.startDate,
    required this.endDate,
    required this.slots,
  });
  final String startDate, endDate;
  final List<FeatureDetail> slots;
}

final class CourseHubSnapshot {
  const CourseHubSnapshot({
    this.termCode,
    this.termName,
    this.graduate,
    this.courses = const [],
    this.sources = const {},
    this.allAssignments = const [],
    this.allLocalTodos = const [],
  });
  final String? termCode, termName;
  final bool? graduate;
  final List<CourseHubCourse> courses;
  final Map<CourseHubSource, CourseHubSourceStatus> sources;
  final List<CourseHubAssignment> allAssignments;
  final List<AgendaEntry> allLocalTodos;
}

typedef CourseHubNextClass = ({
  DateTime start,
  DateTime? end,
  String? place,
  int? beginSection,
  int? endSection,
});
typedef CourseHubJudgeLink = ({String judgeCourseId, String name, bool linked});

final class CourseHubCourse {
  const CourseHubCourse({
    required this.key,
    required this.name,
    required this.courseCode,
    required this.credit,
    required this.teachers,
    required this.slots,
    required this.nextClass,
    required this.spocCourses,
    required this.judgeLinks,
    required this.assignments,
    required this.exams,
    required this.grades,
    this.localTodos = const [],
  });
  final String key, name;
  final String? courseCode, credit;
  final List<String> teachers;
  bool get scheduleLinked => slots.isNotEmpty;
  final List<FeatureDetail> slots;
  final List<Exam> exams;
  final List<Grade> grades;
  final CourseHubNextClass? nextClass;
  final List<SpocCourse> spocCourses;
  final List<CourseHubJudgeLink> judgeLinks;
  final List<CourseHubAssignment> assignments;
  final List<AgendaEntry> localTodos;
}

final class CourseHubAssignment {
  const CourseHubAssignment.spoc(
    SpocAssignmentSummary assignment, {
    this.courseKey,
    this.courseName,
    this.agendaCompleted,
  }) : feature = FeatureId.spoc,
       spoc = assignment,
       judge = null;

  const CourseHubAssignment.judge(
    JudgeAssignmentSummary assignment, {
    this.courseKey,
    this.courseName,
    this.agendaCompleted,
  }) : feature = FeatureId.judge,
       spoc = null,
       judge = assignment;

  final FeatureId feature;
  final SpocAssignmentSummary? spoc;
  final JudgeAssignmentSummary? judge;
  final String? courseKey, courseName;
  final bool? agendaCompleted;

  String get title => spoc?.title ?? judge!.title;
  String get assignmentCourseName => spoc?.courseName ?? judge!.courseName;
  String? get dueTime => spoc != null ? spoc!.dueTime : judge?.dueTime;
  FeatureNavigationTarget? get navigationTarget =>
      spoc != null ? spoc!.navigationTarget : judge?.navigationTarget();
  FeatureReadNavigation? get navigation =>
      spoc != null ? spoc!.readNavigation : judge?.readNavigation();
}
