import 'package:ubaa_bindings/ubaa_bindings.dart' show Week;

import '../feature/catalog.dart';
import '../feature/navigation.dart';
import 'presentation.dart';
import 'school.dart';

Map<String, String> _widgetFields(FeatureNavigationTarget target) =>
    switch (target) {
      OpenFeatureRootTarget(:final feature, :final term) => {
        'view': switch (feature) {
          FeatureId.exam => 'examArranged',
          FeatureId.signin => 'signinPending',
          _ => 'summary',
        },
        if (term != null) 'term': term,
      },
      OpenBykcCourseTarget(:final courseId) => {
        'view': courseId == null ? 'bykcChosenCourses' : 'bykcDetail',
        if (courseId != null) 'courseId': '$courseId',
      },
      OpenSpocDetailTarget(:final assignmentId) => {
        'view': 'spocDetail',
        'assignmentId': assignmentId,
      },
      OpenJudgeDetailTarget(:final courseId, :final assignmentId) => {
        'view': 'judgeDetail',
        'courseId': courseId,
        'assignmentId': assignmentId,
      },
      OpenCgyyOrdersTarget() => {'view': 'cgyyOrders'},
      OpenCgyyLockCodeTarget() => {'view': 'cgyyLockCode'},
      OpenScheduleTarget(:final term) => {
        'view': 'summary',
        if (term != null) 'term': term,
      },
    };

String widgetLink(
  String owner,
  String target, {
  String? date,
  ({String term, int number})? scheduleWeek,
  FeatureNavigationTarget? navigation,
}) => Uri(
  scheme: 'ubaa',
  host: 'widget',
  path: '/open',
  queryParameters: {
    'owner': owner,
    'target': target,
    if (date != null) 'date': date,
    if (scheduleWeek != null) ...{
      'term': scheduleWeek.term,
      'week': '${scheduleWeek.number}',
    },
    if (navigation != null) ...{
      'feature': navigation.feature.name,
      ..._widgetFields(navigation),
    },
  },
).toString();

final class WidgetLaunch {
  const WidgetLaunch(this.target, {this.date, this.navigation});
  final String target;
  final DateTime? date;
  final FeatureNavigationTarget? navigation;
  Future<FeatureNavigationTarget?> scheduleNavigation(
    Future<Week?> Function(DateTime) weekOn,
  ) async {
    if (target != 'schedule' || date == null) return null;
    try {
      final week = await weekOn(date!);
      return week == null
          ? null
          : OpenScheduleTarget(term: week.term, week: week.serialNumber);
    } on Object {
      return null;
    }
  }
}

WidgetLaunch? _scheduleWeekLaunch(Map<String, String> values) {
  final term = values['term'];
  final week = int.tryParse(values['week'] ?? '');
  if (values.length != 4 || term == null || week == null || week < 1) {
    return null;
  }
  return WidgetLaunch(
    'schedule',
    navigation: OpenScheduleTarget(term: term, week: week),
  );
}

WidgetLaunch? parseWidgetLaunch(String raw, {required String? owner}) {
  if (owner == null || owner.isEmpty) return null;
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      uri.scheme != 'ubaa' ||
      uri.host != 'widget' ||
      uri.path != '/open' ||
      uri.hasPort ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment)
    return null;
  try {
    final fields = uri.queryParametersAll;
    if (fields.entries.any(
      (field) =>
          field.value.length != 1 ||
          field.key.runes.length > 128 ||
          field.value.single.trim().isEmpty ||
          field.value.single.runes.length > 128,
    ))
      return null;
    final values = uri.queryParameters;
    if (values['owner'] != owner) return null;
    final target = values['target'];
    if (target == 'home' || target == 'agendaTodo')
      return values.length == 2 ? WidgetLaunch(target!) : null;
    if (target == 'schedule' &&
        (values.containsKey('term') || values.containsKey('week')))
      return _scheduleWeekLaunch(values);
    if (target == 'agenda' || target == 'schedule') {
      final rawDate = values['date'];
      final date = rawDate == null || rawDate.length != 10
          ? null
          : DateTime.tryParse('${rawDate}T00:00:00Z');
      return values.length == 3 && date != null && agendaDate(date) == rawDate
          ? WidgetLaunch(target!, date: date)
          : null;
    }
    if (target != 'feature') return null;
    final feature = AgendaFeature.values.asNameMap()[values['feature']];
    if (!{
      AgendaFeature.bykc,
      AgendaFeature.spoc,
      AgendaFeature.judge,
      AgendaFeature.exam,
      AgendaFeature.cgyy,
      AgendaFeature.ygdk,
    }.contains(feature))
      return null;
    final course = values['courseId'], assignment = values['assignmentId'];
    final bykcId = int.tryParse(course ?? '');
    if (feature == AgendaFeature.bykc &&
            course != null &&
            (bykcId == null || bykcId <= 0) ||
        feature == AgendaFeature.spoc && assignment == null ||
        feature == AgendaFeature.judge &&
            (course == null || assignment == null))
      return null;
    final nav = agendaNavigation(
      AgendaNavigation(
        feature: feature!,
        bykcCourseId: bykcId,
        courseId: course,
        assignmentId: assignment,
        term: values['term'],
      ),
    );
    final expected = _widgetFields(nav);
    final allowed = {'owner', 'target', 'feature', ...expected.keys};
    if (values.keys.any((key) => !allowed.contains(key)) ||
        values['view'] != null && values['view'] != expected['view'])
      return null;
    return WidgetLaunch('feature', navigation: nav);
  } on FormatException {
    return null;
  }
}
