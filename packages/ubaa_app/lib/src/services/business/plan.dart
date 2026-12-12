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
    if (index >= 0 && const {'topic', 'batchAll'}.contains(fields?[index]))
      return false;
    if (m[1] != null &&
        (index < 0 ||
            fields != null &&
                !const {
                  'name',
                  'course',
                  'batchName',
                  'assignment',
                }.contains(fields[index])))
      return false;
  }
  // 序号不是可忽略的修饰语。若模型漏掉序号，不能因为在线只剩一项就改办该项。
  final ordinals = RegExp(r'第\s*[0-9零〇一二两三四五六七八九十百]+');
  if (ordinals
      .allMatches(prompt)
      .any(
        (m) => !names.whereType<String>().any((term) => term.contains(m[0]!)),
      ))
    return false;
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
    r'上午|下午|晚上|(?:[零一二两三四五六七八九十\d]{1,3}点(?:半|\d{1,2}分)?|\d{1,2}[:：]\d{2})',
  );
  return dates.allMatches(prompt).every((m) => plan.day == m[0]) &&
      periods
          .allMatches(prompt)
          .every((m) => plan.period?.contains(m[0]!) == true);
}

extension BusinessTime on BusinessJob {
  bool inTime({String? day, String? start, String? end}) {
    final date = criteria.day;
    final period = criteria.period;
    if (date != null && businessDate(day ?? start) != date) return false;
    if (period == null) return true;
    final time = businessMinute(start);
    final range = businessWindow(period);
    return range != null &&
        time != null &&
        time >= range.from &&
        time < range.to &&
        (range.end == null || businessMinute(end) == range.end);
  }
}
