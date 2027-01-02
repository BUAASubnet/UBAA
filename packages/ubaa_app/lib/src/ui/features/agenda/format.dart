import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:ubaa_app/domain.dart';

import '../../shared/when.dart' show uiDisplayDeadline;

export 'package:ubaa_app/domain.dart'
    show
        campusDate,
        agendaDate,
        agendaWeekdays,
        agendaTime,
        agendaValue,
        agendaNavigation;

const _agendaDateCacheLimit = 2048;
final Map<String, DateTime> _agendaRfc3339Cache = {};
final Map<String, DateTime?> _agendaDayStringCache = {};

/// 解析并缓存 RFC3339 时间到北京时间，避免列表与网格反复调用 DateTime.parse。
DateTime? agendaCachedValue(AgendaTime? value) {
  if (value == null) return null;
  final raw = value.rfc3339;
  final cached = _agendaRfc3339Cache[raw];
  if (cached != null) return cached;
  final parsed = campusDate(DateTime.parse(raw));
  if (_agendaRfc3339Cache.length >= _agendaDateCacheLimit) {
    _agendaRfc3339Cache.remove(_agendaRfc3339Cache.keys.first);
  }
  return _agendaRfc3339Cache[raw] = parsed;
}

/// 解析并缓存日期字符串（如 yyyy-MM-dd 或 ISO-8601 零点）。
DateTime? agendaParseDay(String value) {
  if (_agendaDayStringCache.containsKey(value)) {
    return _agendaDayStringCache[value];
  }
  final parsed = DateTime.tryParse(value);
  if (_agendaDayStringCache.length >= _agendaDateCacheLimit) {
    _agendaDayStringCache.remove(_agendaDayStringCache.keys.first);
  }
  return _agendaDayStringCache[value] = parsed;
}

/// 「11月8日」，列表、日历与详情共用。
String agendaMonthDay(DateTime value) => '${value.month}月${value.day}日';

/// 「11月8日 周日」，列表分组标题与详情共用。
String agendaMonthDayWeek(DateTime value) =>
    '${agendaMonthDay(value)} 周${agendaWeekdays[value.weekday - 1]}';

/// 「09:50」，使用已换算到北京时间的值。
String agendaHm(DateTime value) =>
    '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';
String agendaTitle(AgendaEntry e) => e.local?.content.title ?? e.school!.title;
String agendaSource(AgendaEntry e) => e.local != null
    ? '我的'
    : switch (e.school!.navigation.feature) {
        AgendaFeature.schedule => '课程',
        AgendaFeature.exam => '考试',
        AgendaFeature.bykc => '博雅',
        AgendaFeature.spoc => 'SPOC作业',
        AgendaFeature.judge => '希冀作业',
        AgendaFeature.signin => '每日课程',
        AgendaFeature.cgyy => '研讨室',
        AgendaFeature.ygdk => '阳光打卡',
      };

/// 按展示偏好返回日程截止时间（开启 [adjustMidnight] 且为 00:00 时返回前一天 23:59）。
DateTime? agendaDisplayDue(AgendaEntry entry, {bool adjustMidnight = false}) {
  final due = agendaCachedValue(entry.timing.due);
  if (due == null) return null;
  return entry.timing.kind == AgendaTimingKind.deadline
      ? uiDisplayDeadline(due, adjustMidnight: adjustMidnight)
      : due;
}

String agendaWhen(
  AgendaEntry e, {
  bool adjustMidnight = false,
}) => switch (e.timing.kind) {
  AgendaTimingKind.undated => '无日期',
  AgendaTimingKind.allDay => '全天',
  AgendaTimingKind.deadline => switch (agendaDisplayDue(
    e,
    adjustMidnight: adjustMidnight,
  )) {
    final due? => '${agendaHm(due)} 截止',
    null => '时间待定 截止',
  },
  AgendaTimingKind.period => switch (e.timing.start) {
    null => '时间待定',
    final start =>
      '${start.rfc3339.substring(11, 16)} — ${e.timing.end?.rfc3339.substring(11, 16) ?? '结束时间待定'}',
  },
};
AgendaTime? recurrenceAt(AgendaOccurrence occurrence) =>
    occurrence.recurrenceId == 'undated'
    ? null
    : AgendaTime(rfc3339: occurrence.recurrenceId, timezone: 'Asia/Shanghai');

/// 后台预热的默认日程首屏查询快照，供首次进入日程页首帧同步渲染。
final class AgendaPreloadSnapshot {
  const AgendaPreloadSnapshot({
    required this.accountId,
    required this.accountGeneration,
    required this.term,
    required this.day,
    required this.start,
    required this.end,
    required this.ygdkEnabled,
    required this.ygdkTermDone,
    required this.loadedAt,
    required this.result,
  });

  final String accountId;
  final int accountGeneration;
  final String term;
  final DateTime day;
  final DateTime start;
  final DateTime end;
  final bool ygdkEnabled;
  final bool ygdkTermDone;
  final DateTime loadedAt;
  final AgendaQueryResult result;
}

/// 计算默认查询窗口（覆盖当月日历网格与当前列表范围，开启 00:00 前移时顺延 1 天）。
({DateTime start, DateTime end}) agendaDefaultListQueryWindow(
  DateTime focusDay, {
  DateTime? from,
  DateTime? to,
  bool adjustMidnight = false,
}) {
  final day = agendaDay(focusDay);
  final rangeFrom = from ?? day;
  final rangeTo = to ?? day.add(const Duration(days: 38));
  final monthStart = DateTime.utc(day.year, day.month);
  final month = monthStart.subtract(Duration(days: monthStart.weekday - 1));
  final monthEnd = month.add(const Duration(days: 42));
  final start = rangeFrom.isBefore(month) ? rangeFrom : month;
  final baseEnd = rangeTo.isAfter(monthEnd) ? rangeTo : monthEnd;
  final end = adjustMidnight ? baseEnd.add(const Duration(days: 1)) : baseEnd;
  return (start: start, end: end);
}

/// 宿主同步投影给 [AgendaView] 的实时日程服务、状态与学期。
final class AgendaLiveState {
  const AgendaLiveState({
    this.service,
    this.failure,
    this.ready = false,
    this.term = '',
    this.revision = 0,
  });

  final AgendaService? service;
  final AgendaFailure? failure;

  /// 当本账号离线日程存储已成功完成 `openAccount()` 且未失败时为 `true`。
  final bool ready;
  final String term;
  final int revision;

  @override
  bool operator ==(Object other) =>
      other is AgendaLiveState &&
      identical(other.service, service) &&
      other.failure == failure &&
      other.ready == ready &&
      other.term == term &&
      other.revision == revision;

  @override
  int get hashCode => Object.hash(service, failure, ready, term, revision);
}

/// 移动端系统日历单向同步界面入口；桌面端为 null。
final class SystemCalendarSyncAccess {
  const SystemCalendarSyncAccess({
    required this.state,
    required this.setEnabled,
    required this.updateSources,
    required this.setIncludeCompleted,
    required this.syncNow,
    required this.openAppSettings,
  });

  final ValueListenable<SystemCalendarSyncState> state;
  final Future<void> Function(bool enabled) setEnabled;
  final Future<void> Function(Set<SystemCalendarSource> sources) updateSources;
  final Future<void> Function(bool includeCompleted) setIncludeCompleted;
  final Future<void> Function() syncNow;
  final Future<void> Function() openAppSettings;
}

/// 本机日程入口所需的服务与状态由宿主一起投影。
final class AgendaAccess {
  const AgendaAccess({
    this.service,
    this.failure,
    this.term = '',
    this.liveState,
    this.onChanged,
    this.prepareSync,
    this.ensureSchedule,
    this.saveFile,
    this.systemCalendar,
    this.takePreloadedSnapshot,
  });
  final AgendaService? service;
  final AgendaFailure? failure;
  final String term;
  final ValueListenable<AgendaLiveState>? liveState;
  final void Function()? onChanged;
  final AgendaSyncPrepare? prepareSync;
  final Future<void> Function()? ensureSchedule;
  final AgendaSaveFile? saveFile;
  final SystemCalendarSyncAccess? systemCalendar;
  final AgendaPreloadSnapshot? Function()? takePreloadedSnapshot;
}

final _weeksBracketPattern = RegExp(r'^(.*?)(?:\[([^\]]+)\])?$');
final _commaPattern = RegExp(r'[,，]');
final _weekSuffixPattern = RegExp(r'周$');
final _weekPiecePattern = RegExp(r'^\d+(–\d+)?[单双]?$');
final _teacherBracketPattern = RegExp(r'\[([^\]]+)\]');

/// 「1-5周,7-13周[理论]」写成「1–5、7–13 周 · 理论」；认不出的格式原样返回。
String agendaWeeksLabel(String raw) {
  final match = _weeksBracketPattern.firstMatch(raw.trim());
  if (match == null) return raw;
  final pieces = [
    for (final piece in match[1]!.split(_commaPattern))
      piece.trim().replaceFirst(_weekSuffixPattern, '').replaceAll('-', '–'),
  ];
  if (pieces.isEmpty || !pieces.every(_weekPiecePattern.hasMatch)) {
    return raw;
  }
  final kind = match[2]?.trim();
  return '${pieces.join('、')} 周${kind == null || kind.isEmpty ? '' : ' · $kind'}';
}

/// 「葛宁[主讲],王五[辅讲]」写成「葛宁（主讲）、王五（辅讲）」。
String agendaTeacherLabel(String raw) => raw
    .split(_commaPattern)
    .map((name) => name.trim())
    .where((name) => name.isNotEmpty)
    .map(
      (name) =>
          name.replaceAllMapped(_teacherBracketPattern, (m) => '（${m[1]}）'),
    )
    .join('、');
