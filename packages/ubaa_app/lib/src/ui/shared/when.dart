import 'package:clock/clock.dart';
import 'package:intl/intl.dart';
import 'package:ubaa_app/domain.dart' show homeCampusTime;

const uiWeekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

/// 返回中文星期简称，如「周一」至「周日」。
String uiWeekdayLabel(DateTime time) => uiWeekdays[time.weekday - 1];

final _isoDateFormat = DateFormat('yyyy-MM-dd');
final _isoMonthFormat = DateFormat('yyyy-MM');
final _isoDateTimeFormat = DateFormat("yyyy-MM-dd'T'HH:mm:ss");
final _dateTimeFormat = DateFormat('yyyy-MM-dd HH:mm');
final _shortDateTimeFormat = DateFormat('MM-dd HH:mm');
final _clockFormat = DateFormat('HH:mm');

String uiFormatIsoDate(DateTime t) => _isoDateFormat.format(t);
String uiFormatIsoMonth(DateTime t) => _isoMonthFormat.format(t);
String uiFormatIsoDateTime(DateTime t) => _isoDateTimeFormat.format(t);
String uiFormatDateTime(DateTime t) => _dateTimeFormat.format(t);
String uiFormatShortDateTime(DateTime t) => _shortDateTimeFormat.format(t);

/// 转为校园时区后格式化为 `yyyy-MM-dd HH:mm`。
String uiCampusDateTime(DateTime t) => uiFormatDateTime(homeCampusTime(t));

/// 完整中文日期，如 `2026年11月8日`。
String uiFullDay(DateTime t) => '${t.year}年${t.month}月${t.day}日';

/// 当前校园墙上时间。
DateTime uiCampusNow() => homeCampusTime(clock.now());

final _dateTime = RegExp(
  r'^(\d{4})-(\d{1,2})-(\d{1,2})(?:[ T](\d{1,2}):(\d{2})(?::(\d{2}))?)?',
);
final _clockOnly = RegExp(r'^(\d{1,2}):(\d{2})(?::\d{2})?$');

/// 解析上游的校园时间文本；只有“HH:mm”时按 [day] 当天处理。
DateTime? uiParseCampusTime(String? raw, {DateTime? day}) {
  final text = raw?.trim() ?? '';
  if (text.isEmpty) return null;
  if (_dateTime.firstMatch(text) case final m?) {
    return DateTime(
      int.parse(m[1]!),
      int.parse(m[2]!),
      int.parse(m[3]!),
      int.parse(m[4] ?? '0'),
      int.parse(m[5] ?? '0'),
      int.parse(m[6] ?? '0'),
    );
  }
  if (_clockOnly.firstMatch(text) case final m?) {
    final base = day ?? uiCampusNow();
    return DateTime(
      base.year,
      base.month,
      base.day,
      int.parse(m[1]!),
      int.parse(m[2]!),
    );
  }
  return null;
}

bool _hasClock(String raw) => raw.contains(':');

String uiClock(DateTime t) => _clockFormat.format(t);

/// “11月8日”；跨年时带年份。
String uiDay(DateTime t, {DateTime? now}) {
  final current = now ?? uiCampusNow();
  return t.year == current.year ? '${t.month}月${t.day}日' : uiFullDay(t);
}

/// 判断时刻是否为当日 00:00（秒与亚秒均为 0）。
bool uiIsMidnight(DateTime time) =>
    time.hour == 0 &&
    time.minute == 0 &&
    time.second == 0 &&
    time.millisecond == 0 &&
    time.microsecond == 0;

/// 按偏好将 00:00 截止时间显示为前一天 23:59；仅用于展示，不改真实截止判定。
DateTime uiDisplayDeadline(DateTime deadline, {bool adjustMidnight = false}) =>
    adjustMidnight && uiIsMidnight(deadline)
    ? deadline.subtract(const Duration(minutes: 1))
    : deadline;

/// 去掉秒并改成“11月8日 23:59”；无法解析时原样返回。
String uiShortDateTime(String raw, {DateTime? now, DateTime? parsed}) {
  final trimmed = raw.trim();
  final t = parsed ?? uiParseCampusTime(trimmed, day: now);
  if (t == null) return trimmed;
  final day = _dateTime.hasMatch(trimmed) ? uiDay(t, now: now) : null;
  return [?day, if (_hasClock(trimmed)) uiClock(t)].join(' ');
}

/// 截止时间短格式：开启 [adjustMidnight] 且原时间带 00:00 钟点时显示为前一天 23:59。
String uiShortDeadline(
  String raw, {
  DateTime? now,
  DateTime? parsed,
  bool adjustMidnight = false,
}) {
  final trimmed = raw.trim();
  final t = parsed ?? uiParseCampusTime(trimmed, day: now);
  if (t == null) return trimmed;
  final hasClock = _hasClock(trimmed);
  final display = hasClock
      ? uiDisplayDeadline(t, adjustMidnight: adjustMidnight)
      : t;
  final day = _dateTime.hasMatch(trimmed) ? uiDay(display, now: now) : null;
  return [?day, if (hasClock) uiClock(display)].join(' ');
}

/// 时间段：同一天只写一次日期，例如“11月7日 19:00–20:00”。
/// [withDate] 为 false 时只保留时刻（例如今天的签到列表）。
String? uiShortRange(
  String? start,
  String? end, {
  bool withDate = true,
  DateTime? now,
}) {
  final a = uiParseCampusTime(start, day: now);
  final b = uiParseCampusTime(end, day: now);
  if (a == null || b == null) {
    final s = start == null ? null : uiShortDateTime(start, now: now);
    final e = end == null ? null : uiShortDateTime(end, now: now);
    if ((s ?? '').isNotEmpty && (e ?? '').isNotEmpty) return '$s–$e';
    if ((s ?? '').isNotEmpty) return '$s 开始';
    if ((e ?? '').isNotEmpty) return '$e 结束';
    return null;
  }
  final sameDay = a.year == b.year && a.month == b.month && a.day == b.day;
  final datePart = withDate && _dateTime.hasMatch(start!.trim())
      ? '${uiDay(a, now: now)} '
      : '';
  if (sameDay) return '$datePart${uiClock(a)}–${uiClock(b)}';
  return '${uiShortDateTime(start!, now: now)}–${uiShortDateTime(end!, now: now)}';
}

/// 截止提示：“已截止”“今天截止”“明天截止”“还有 N 天”。
/// 逾期判定始终依据真实 [deadline]，日历天差按 [adjustMidnight] 显示日期计算。
String? uiDeadlineHint(
  DateTime deadline, {
  DateTime? now,
  bool adjustMidnight = false,
}) {
  final current = now ?? uiCampusNow();
  if (!deadline.isAfter(current)) return '已截止';
  final display = uiDisplayDeadline(deadline, adjustMidnight: adjustMidnight);
  final days = DateTime(
    display.year,
    display.month,
    display.day,
  ).difference(DateTime(current.year, current.month, current.day)).inDays;
  return switch (days) {
    <= 0 => '今天截止',
    1 => '明天截止',
    _ => '还有 $days 天',
  };
}
