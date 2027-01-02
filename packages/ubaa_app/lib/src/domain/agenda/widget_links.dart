import 'package:ubaa_bindings/ubaa_bindings.dart' show Week;

import '../feature/catalog.dart';
import '../feature/navigation.dart';
import 'presentation.dart';
import 'school.dart';

/// 通用深链可定位的壳层工具与校园服务目标。
enum AppLaunchUtility {
  settings('settings'),
  dataPrivacy('data_privacy'),
  about('about'),
  bhpan('bhpan'),
  mail('mail'),
  cloudPrint('cloud_print'),
  ihome('ihome'),
  repair('repair'),
  finance('finance'),
  dormitory('dormitory'),
  libraryLoans('library_loans'),
  healthCloud('health_cloud');

  const AppLaunchUtility(this.wireName);

  final String wireName;

  static AppLaunchUtility? parse(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    for (final value in values) {
      if (value.name == raw || value.wireName == raw) return value;
    }
    return null;
  }
}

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
      OpenLibbookBookingsTarget() => {'view': 'libbookBookings'},
      OpenScheduleTarget(:final term, :final week) => {
        'view': 'summary',
        if (term != null) 'term': term,
        if (week != null) 'week': '$week',
      },
    };

/// 生成桌面小组件专用深链（`ubaa://widget/open?...`）。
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

/// 生成统一应用深链（`ubaa://open?...`），供通知与跨模块直达复用。
String appLaunchLink(
  String owner,
  String target, {
  int? generation,
  bool forceRefresh = false,
  String? date,
  ({String term, int number})? scheduleWeek,
  FeatureNavigationTarget? navigation,
  AppLaunchUtility? utility,
  String? openUid,
}) => Uri(
  scheme: 'ubaa',
  host: 'open',
  queryParameters: {
    'owner': owner,
    'target': target,
    if (generation != null) 'generation': '$generation',
    if (forceRefresh) 'forceRefresh': 'true',
    if (date != null) 'date': date,
    if (scheduleWeek != null) ...{
      'term': scheduleWeek.term,
      'week': '${scheduleWeek.number}',
    },
    if (navigation != null) ...{
      'feature': navigation.feature.name,
      ..._widgetFields(navigation),
    },
    if (utility != null) 'utility': utility.name,
    if (openUid != null && openUid.isNotEmpty) 'openUid': openUid,
  },
).toString();

/// 统一的应用深链目标模型，兼容小组件（`ubaa://widget/open`）与通知（`ubaa://open`）。
sealed class AppLaunch {
  const AppLaunch({
    this.generation,
    this.forceRefresh = false,
    this.isWidgetLink = false,
  });

  /// 会话单调代次保护；非空时宿主拒绝退登前旧会话或更小代次请求，允许同批不同提醒正常打开。
  final int? generation;

  /// 为 true 时触发目标页绕过缓存进行在线刷新（`supersedeInFlight`）。
  final bool forceRefresh;

  /// 区分来自桌面小组件（`ubaa://widget/open`）还是通用深链（`ubaa://open`）。
  final bool isWidgetLink;
}

final class HomeAppLaunch extends AppLaunch {
  const HomeAppLaunch({
    super.generation,
    super.forceRefresh,
    super.isWidgetLink,
  });
}

final class AgendaTodoAppLaunch extends AppLaunch {
  const AgendaTodoAppLaunch({
    super.generation,
    super.forceRefresh,
    super.isWidgetLink,
  });
}

final class AgendaAppLaunch extends AppLaunch {
  const AgendaAppLaunch({
    this.date,
    super.generation,
    super.forceRefresh,
    super.isWidgetLink,
  });

  final DateTime? date;
}

final class ScheduleAppLaunch extends AppLaunch {
  const ScheduleAppLaunch({
    this.date,
    this.navigation,
    super.generation,
    super.forceRefresh,
    super.isWidgetLink,
  });

  final DateTime? date;
  final OpenScheduleTarget? navigation;

  Future<FeatureNavigationTarget?> scheduleNavigation(
    Future<Week?> Function(DateTime) weekOn,
  ) async {
    if (navigation != null) return navigation;
    if (date == null) return null;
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

final class FeatureAppLaunch extends AppLaunch {
  const FeatureAppLaunch({
    required this.navigation,
    super.generation,
    super.forceRefresh,
    super.isWidgetLink,
  });

  final FeatureNavigationTarget navigation;
  FeatureId get feature => navigation.feature;
}

final class UtilityAppLaunch extends AppLaunch {
  const UtilityAppLaunch({
    required this.utility,
    this.openUid,
    super.generation,
    super.forceRefresh,
    super.isWidgetLink,
  });

  final AppLaunchUtility utility;

  /// 校园邮箱定位具体邮件的 UID（整数或字符串形式）。
  final String? openUid;
}

FeatureId? _parseFeatureId(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  for (final item in FeatureId.values) {
    if (item.name == raw || item.wireName == raw) return item;
  }
  return null;
}

DateTime? _parseStrictDate(String? rawDate) {
  if (rawDate == null || rawDate.length != 10) return null;
  final date = DateTime.tryParse('${rawDate}T00:00:00Z');
  return date != null && agendaDate(date) == rawDate ? date : null;
}

ScheduleAppLaunch? _parseScheduleWeekLaunch(
  Map<String, String> values,
  Set<String> coreKeys, {
  required int? generation,
  required bool forceRefresh,
  required bool isWidgetLink,
}) {
  final term = values['term'];
  final week = int.tryParse(values['week'] ?? '');
  if (coreKeys.length != 2 ||
      !coreKeys.contains('term') ||
      !coreKeys.contains('week') ||
      term == null ||
      week == null ||
      week < 1) {
    return null;
  }
  return ScheduleAppLaunch(
    navigation: OpenScheduleTarget(term: term, week: week),
    generation: generation,
    forceRefresh: forceRefresh,
    isWidgetLink: isWidgetLink,
  );
}

FeatureAppLaunch? _parseLegacyWidgetFeature(
  Map<String, String> values,
  Set<String> coreKeys, {
  required int? generation,
  required bool forceRefresh,
}) {
  final feature = AgendaFeature.values.asNameMap()[values['feature']];
  if (!{
    AgendaFeature.bykc,
    AgendaFeature.spoc,
    AgendaFeature.judge,
    AgendaFeature.exam,
    AgendaFeature.cgyy,
    AgendaFeature.ygdk,
  }.contains(feature)) {
    return null;
  }
  final course = values['courseId'], assignment = values['assignmentId'];
  final bykcId = int.tryParse(course ?? '');
  if (feature == AgendaFeature.bykc &&
          course != null &&
          (bykcId == null || bykcId <= 0) ||
      feature == AgendaFeature.spoc && assignment == null ||
      feature == AgendaFeature.judge &&
          (course == null || assignment == null)) {
    return null;
  }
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
  final allowedCore = {'feature', ...expected.keys};
  if (coreKeys.any((key) => !allowedCore.contains(key)) ||
      values['view'] != null && values['view'] != expected['view']) {
    return null;
  }
  return FeatureAppLaunch(
    navigation: nav,
    generation: generation,
    forceRefresh: forceRefresh,
    isWidgetLink: true,
  );
}

FeatureAppLaunch? _parseUniversalFeature(
  Map<String, String> values,
  Set<String> coreKeys, {
  required int? generation,
  required bool forceRefresh,
}) {
  final feature = _parseFeatureId(values['feature']);
  if (feature == null) return null;
  final view = values['view'];
  final course = values['courseId'];
  final assignment = values['assignmentId'];
  final term = values['term'];
  final rawWeek = values['week'];

  FeatureNavigationTarget? nav;
  switch (feature) {
    case FeatureId.schedule:
      final week = rawWeek == null ? null : int.tryParse(rawWeek);
      if (rawWeek != null && (week == null || week < 1)) return null;
      nav = OpenScheduleTarget(term: term, week: week);
    case FeatureId.bykc:
      final bykcId = course == null ? null : int.tryParse(course);
      if (course != null && (bykcId == null || bykcId <= 0)) return null;
      if (view == 'bykcDetail' && bykcId == null) return null;
      nav = bykcId != null || view == 'bykcChosenCourses'
          ? OpenBykcCourseTarget(courseId: bykcId)
          : const OpenFeatureRootTarget(feature: FeatureId.bykc);
    case FeatureId.spoc:
      if (assignment != null) {
        nav = OpenSpocDetailTarget(assignmentId: assignment);
      } else if (view == 'spocDetail') {
        return null;
      } else {
        nav = const OpenFeatureRootTarget(feature: FeatureId.spoc);
      }
    case FeatureId.judge:
      if (course != null && assignment != null) {
        nav = OpenJudgeDetailTarget(courseId: course, assignmentId: assignment);
      } else if (view == 'judgeDetail' ||
          course != null ||
          assignment != null) {
        return null;
      } else {
        nav = const OpenFeatureRootTarget(feature: FeatureId.judge);
      }
    case FeatureId.cgyy:
      nav = switch (view) {
        'cgyyLockCode' => const OpenCgyyLockCodeTarget(),
        'cgyyOrders' || null => const OpenCgyyOrdersTarget(),
        'summary' => const OpenFeatureRootTarget(feature: FeatureId.cgyy),
        _ => null,
      };
      if (nav == null) return null;
    case FeatureId.hangzhouCgyy:
      nav = view == 'cgyyOrders'
          ? const OpenCgyyOrdersTarget(feature: FeatureId.hangzhouCgyy)
          : const OpenFeatureRootTarget(feature: FeatureId.hangzhouCgyy);
    case FeatureId.exam:
    case FeatureId.grades:
      nav = OpenFeatureRootTarget(feature: feature, term: term);
    case FeatureId.libbook:
      nav = switch (view) {
        'libbookBookings' => const OpenLibbookBookingsTarget(),
        'summary' ||
        null => const OpenFeatureRootTarget(feature: FeatureId.libbook),
        _ => null,
      };
      if (nav == null) return null;
    case FeatureId.ygdk:
    case FeatureId.signin:
    case FeatureId.classroom:
    case FeatureId.evaluation:
      nav = OpenFeatureRootTarget(feature: feature);
  }

  final expected = _widgetFields(nav);
  final allowedCore = {'feature', ...expected.keys};
  if (coreKeys.any((key) => !allowedCore.contains(key))) return null;
  if (view != null && view != expected['view']) return null;
  return FeatureAppLaunch(
    navigation: nav,
    generation: generation,
    forceRefresh: forceRefresh,
    isWidgetLink: false,
  );
}

/// 解析小组件（`ubaa://widget/open?...`）或通用通知深链（`ubaa://open?...`）。
///
/// 严格校验当前账号 `owner`、查询参数白名单与类型安全，拒绝未知参数或跨账号跳转。
AppLaunch? parseAppLaunch(String raw, {required String? owner}) {
  if (owner == null || owner.isEmpty) return null;
  final uri = Uri.tryParse(raw);
  if (uri == null ||
      uri.scheme != 'ubaa' ||
      uri.hasPort ||
      uri.userInfo.isNotEmpty ||
      uri.hasFragment) {
    return null;
  }
  final isWidgetLink = uri.host == 'widget' && uri.path == '/open';
  final isUniversalLink =
      uri.host == 'open' && (uri.path.isEmpty || uri.path == '/');
  if (!isWidgetLink && !isUniversalLink) return null;

  try {
    final fields = uri.queryParametersAll;
    if (fields.entries.any(
      (field) =>
          field.value.length != 1 ||
          field.key.runes.length > 128 ||
          field.value.single.trim().isEmpty ||
          field.value.single.runes.length > 128,
    )) {
      return null;
    }
    final values = uri.queryParameters;
    if (values['owner'] != owner) return null;

    int? generation;
    if (values.containsKey('generation')) {
      final parsed = int.tryParse(values['generation']!);
      if (parsed == null || parsed < 0) return null;
      generation = parsed;
    }

    var forceRefresh = false;
    if (values.containsKey('forceRefresh')) {
      final rawForce = values['forceRefresh'];
      if (rawForce == 'true') {
        forceRefresh = true;
      } else if (rawForce != 'false') {
        return null;
      }
    }

    final target = values['target'];
    if (target == null) return null;
    final coreKeys = {
      for (final key in values.keys)
        if (key != 'owner' &&
            key != 'target' &&
            key != 'generation' &&
            key != 'forceRefresh')
          key,
    };

    switch (target) {
      case 'home':
        return coreKeys.isEmpty
            ? HomeAppLaunch(
                generation: generation,
                forceRefresh: forceRefresh,
                isWidgetLink: isWidgetLink,
              )
            : null;
      case 'agendaTodo':
        return coreKeys.isEmpty
            ? AgendaTodoAppLaunch(
                generation: generation,
                forceRefresh: forceRefresh,
                isWidgetLink: isWidgetLink,
              )
            : null;
      case 'agenda':
        if (coreKeys.isEmpty && isUniversalLink) {
          return AgendaAppLaunch(
            generation: generation,
            forceRefresh: forceRefresh,
            isWidgetLink: false,
          );
        }
        final date = _parseStrictDate(values['date']);
        return coreKeys.length == 1 && coreKeys.contains('date') && date != null
            ? AgendaAppLaunch(
                date: date,
                generation: generation,
                forceRefresh: forceRefresh,
                isWidgetLink: isWidgetLink,
              )
            : null;
      case 'schedule':
        if (values.containsKey('term') || values.containsKey('week')) {
          return _parseScheduleWeekLaunch(
            values,
            coreKeys,
            generation: generation,
            forceRefresh: forceRefresh,
            isWidgetLink: isWidgetLink,
          );
        }
        if (coreKeys.isEmpty && isUniversalLink) {
          return ScheduleAppLaunch(
            generation: generation,
            forceRefresh: forceRefresh,
            isWidgetLink: false,
          );
        }
        final date = _parseStrictDate(values['date']);
        return coreKeys.length == 1 && coreKeys.contains('date') && date != null
            ? ScheduleAppLaunch(
                date: date,
                generation: generation,
                forceRefresh: forceRefresh,
                isWidgetLink: isWidgetLink,
              )
            : null;
      case 'feature':
        return isWidgetLink
            ? _parseLegacyWidgetFeature(
                values,
                coreKeys,
                generation: generation,
                forceRefresh: forceRefresh,
              )
            : _parseUniversalFeature(
                values,
                coreKeys,
                generation: generation,
                forceRefresh: forceRefresh,
              );
      case 'utility':
        final utility = AppLaunchUtility.parse(values['utility']);
        if (utility == null) return null;
        final openUid = values['openUid'];
        final allowedCore = {
          'utility',
          if (utility == AppLaunchUtility.mail) 'openUid',
        };
        if (coreKeys.any((key) => !allowedCore.contains(key))) return null;
        return UtilityAppLaunch(
          utility: utility,
          openUid: openUid,
          generation: generation,
          forceRefresh: forceRefresh,
          isWidgetLink: isWidgetLink,
        );
      default:
        return null;
    }
  } on FormatException {
    return null;
  }
}
