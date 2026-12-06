import 'package:flutter/foundation.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

const homeRelevantFeatures = <FeatureId>[
  FeatureId.schedule,
  FeatureId.signin,
  FeatureId.spoc,
  FeatureId.judge,
  FeatureId.ygdk,
  FeatureId.exam,
  FeatureId.bykc,
  FeatureId.cgyy,
];

bool sameHomeInputs(
  Map<FeatureId, FeatureSnapshot> current,
  Map<FeatureId, FeatureSnapshot> next,
) {
  for (final feature in homeRelevantFeatures) {
    if (current[feature] != next[feature]) return false;
  }
  return true;
}

bool sameHomeState(HomeState a, HomeState b) {
  if (a.offline != b.offline ||
      a.projected != b.projected ||
      a.busy != b.busy ||
      a.refining != b.refining ||
      a.projectionFailure != b.projectionFailure ||
      a.updatedAt != b.updatedAt ||
      !identical(a.week, b.week) ||
      a.schedule.date != b.schedule.date ||
      a.schedule.tomorrow != b.schedule.tomorrow ||
      a.schedule.remote != b.schedule.remote ||
      !_sameSnapshot(a.schedule.snapshot, b.schedule.snapshot) ||
      a.now.year != b.now.year ||
      a.now.month != b.now.month ||
      a.now.day != b.now.day ||
      a.now.hour != b.now.hour ||
      a.now.minute != b.now.minute) {
    return false;
  }
  if (a.sources.length != b.sources.length) return false;
  for (final entry in a.sources.entries) {
    final other = b.sources[entry.key];
    if (other == null || !_sameSnapshot(entry.value, other)) return false;
  }
  return sameTodos(a.todos, b.todos);
}

bool _sameReadContext(FeatureReadContext? a, FeatureReadContext? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return false;
  return a.requestRevision == b.requestRevision && a.hasSameQuery(b.query);
}

bool _sameSnapshot(FeatureSnapshot a, FeatureSnapshot b) =>
    identical(a, b) ||
    (a.feature == b.feature &&
        a.status == b.status &&
        a.summary == b.summary &&
        a.overview == b.overview &&
        listEquals(a.details, b.details) &&
        a.error == b.error &&
        a.resolvedRoute == b.resolvedRoute &&
        a.pagination == b.pagination &&
        a.updatedAt == b.updatedAt &&
        _sameReadContext(a.readContext, b.readContext) &&
        a.evidence == b.evidence &&
        a.refining == b.refining);

bool sameTodos(List<HomeTodo> a, List<HomeTodo> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final x = a[i], y = b[i];
    if (x.id != y.id ||
        x.title != y.title ||
        x.subtitle != y.subtitle ||
        x.feature != y.feature ||
        x.statusLabel != y.statusLabel ||
        x.timeLabel != y.timeLabel ||
        x.sortTime != y.sortTime ||
        x.soon != y.soon ||
        x.local != y.local ||
        x.localKind != y.localKind ||
        x.color != y.color ||
        x.deadline != y.deadline ||
        x.startsAt != y.startsAt ||
        x.endsAt != y.endsAt ||
        x.navigation?.feature != y.navigation?.feature ||
        (x.navigation == null) != (y.navigation == null) ||
        (x.navigation != null &&
            !x.navigation!.query.hasSameParameters(y.navigation!.query)) ||
        x.signinAction?.scheduleId != y.signinAction?.scheduleId ||
        x.signinAction?.eligibility != y.signinAction?.eligibility ||
        x.signin?.actionTarget != y.signin?.actionTarget ||
        x.signin?.signStatus != y.signin?.signStatus ||
        x.signin?.classBeginTime != y.signin?.classBeginTime ||
        x.signin?.classEndTime != y.signin?.classEndTime)
      return false;
  }
  return true;
}
