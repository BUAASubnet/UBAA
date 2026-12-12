part of 'job.dart';

/// 明示名称和时间限定不可被提议省略或缩短。这里不根据文本决定是否允许办理。
bool coversBusinessLimits(String prompt, BridgeAiBusinessDecision decision) {
  final plan = decision.plan;
  final names = {
    ...plan.terms,
    ...plan.exclude,
    ...decision.preferred,
    plan.folder,
    plan.destination,
    plan.newName,
  };
  final fields = decision.fields;
  if (fields != null && fields.length != plan.terms.length) return false;
  final quoted = RegExp(
    r'《([^》]+)》|「([^」]+)」|“([^”]+)”|『([^』]+)』|"([^"]+)"|‘([^’]+)’',
  );
  for (final m in quoted.allMatches(prompt)) {
    final name = m[0]!.substring(1, m[0]!.length - 1);
    if (!names.contains(name)) return false;
    final index = plan.terms.indexOf(name);
    if (index >= 0 && fields?[index] == 'topic') return false;
    if (m[1] != null &&
        (index < 0 ||
            fields != null &&
                !const {'name', 'course'}.contains(fields[index])))
      return false;
  }
  // 比对原文的完整数字段，不能把 101 截成 01，也不能让日期中的 01 充当座号。
  final numbers = RegExp(r'[0-9]+');
  final supplied = [...names.whereType<String>(), ?plan.day, ?plan.period];
  final represented = supplied
      .expand(numbers.allMatches)
      .map((m) => m[0])
      .toList();
  for (final match in numbers.allMatches(prompt)) {
    if (!represented.remove(match[0])) return false;
  }
  if (fields != null) {
    for (final (i, field) in fields.indexed) {
      if (field == 'topic' &&
          (!decision.allowChoice ||
              plan.operation != BridgeAiBusiness.bykcSelect ||
              numbers.hasMatch(plan.terms[i])))
        return false;
    }
  }
  final dates = RegExp(
    r'今天|明天|后天|[本这下]周[一二三四五六日天]|\d{4}-\d{1,2}-\d{1,2}|\d{1,2}/\d{1,2}|\d{1,2}月\d{1,2}日?',
  );
  final periods = RegExp(
    r'上午|下午|晚上|\d{1,2}:\d{2}(?:\s*[-–—至到]\s*\d{1,2}:\d{2})?',
  );
  return dates.allMatches(prompt).every((m) => plan.day == m[0]) &&
      periods.allMatches(prompt).every((m) => plan.period == m[0]);
}

String? businessDate(String? raw) {
  if (raw == null) return null;
  final today = homeCampusTime(clock.now());
  final offset = const {'今天': 0, '明天': 1, '后天': 2}[raw];
  if (offset != null)
    return homeDateKey(
      DateTime.utc(today.year, today.month, today.day + offset),
    );
  final weekday = RegExp(r'^(本|这|下)周([一二三四五六日天])$').firstMatch(raw);
  if (weekday != null) {
    final day = '一二三四五六日'.indexOf(weekday[2]!.replaceAll('天', '日')) + 1;
    return homeDateKey(
      DateTime.utc(
        today.year,
        today.month,
        today.day - today.weekday + day + (weekday[1] == '下' ? 7 : 0),
      ),
    );
  }
  final md = RegExp(r'^(\d{1,2})(?:/|月)(\d{1,2})日?$').firstMatch(raw);
  if (md != null) {
    final month = int.parse(md[1]!), day = int.parse(md[2]!);
    final year = today.year + (month < today.month ? 1 : 0);
    final date = homeParseDate('$year-$month-$day');
    return date == null ? null : homeDateKey(date);
  }
  final date = homeParseDate(raw);
  return date == null ? null : homeDateKey(date);
}

int? _minute(String? raw) {
  if (raw == null) return null;
  final m = RegExp(
    r'^(?:\d{4}-\d{1,2}-\d{1,2}[ T])?(\d{1,2}):(\d{2})(?::\d{2})?$',
  ).firstMatch(raw.trim());
  if (m == null) return null;
  final h = int.parse(m[1]!), min = int.parse(m[2]!);
  return h < 24 && min < 60 ? h * 60 + min : null;
}

({int from, int to, int? end})? businessWindow(String raw) {
  final range = const {'上午': (0, 12), '下午': (12, 18), '晚上': (18, 24)}[raw];
  if (range != null) return (from: range.$1 * 60, to: range.$2 * 60, end: null);
  final parts = raw.split(RegExp(r'\s*[-–—至到]\s*'));
  final from = _minute(parts.first);
  if (from == null || parts.length > 2) return null;
  final end = parts.length == 2 ? _minute(parts.last) : null;
  if (parts.length == 2 && (end == null || end <= from)) return null;
  return (from: from, to: from + 1, end: end);
}

extension BusinessTime on BusinessJob {
  bool inTime({String? day, String? start, String? end}) {
    final date = criteria.day;
    final period = criteria.period;
    if (date != null && businessDate(day ?? start) != date) return false;
    if (period == null) return true;
    final time = _minute(start);
    final range = businessWindow(period);
    return range != null &&
        time != null &&
        time >= range.from &&
        time < range.to &&
        (range.end == null || _minute(end) == range.end);
  }
}
