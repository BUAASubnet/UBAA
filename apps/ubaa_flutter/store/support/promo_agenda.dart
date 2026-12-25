import 'package:ubaa_app/domain.dart';

import 'promo_data.dart';
import 'promo_schoolwork.dart';

AgendaTime _time(DateTime date, String hhmm) =>
    AgendaTime(rfc3339: storeRfc3339(date, hhmm), timezone: 'Asia/Shanghai');

AgendaEntry storeAssignmentAgenda(StoreAssignment assignment) {
  final due = _time(assignment.date, assignment.dueTime);
  final timing = AgendaTiming(kind: AgendaTimingKind.deadline, due: due);
  return AgendaEntry(
    school: SchoolAgendaItem(
      key: SchoolAgendaKey(source: 'spoc', upstreamId: assignment.id),
      timing: timing,
      sortTime: due,
      title: assignment.title,
      subtitle: assignment.course.name,
      statusLabel: assignment.statusLabel,
      upstreamStatus: AgendaUpstreamStatus(
        feature: AgendaFeature.spoc,
        completed: assignment.submitted,
        submission: assignment.submitted
            ? AgendaSubmission.submitted
            : AgendaSubmission.unsubmitted,
      ),
      navigation: AgendaNavigation(
        feature: AgendaFeature.spoc,
        assignmentId: assignment.id,
      ),
      homeTodo: !assignment.submitted,
    ),
    timing: timing,
    sortTime: due,
    soon:
        !assignment.submitted &&
        DateTime.parse(due.rfc3339).difference(storeNow) <=
            const Duration(days: 2),
    completed: assignment.submitted,
    hidden: false,
  );
}
