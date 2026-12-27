import 'package:intl/intl.dart';

String? uiNonBlank(String? value) =>
    value == null || value.trim().isEmpty ? null : value;

String? uiTimeRange(String? start, String? end) {
  final first = uiNonBlank(start);
  final last = uiNonBlank(end);
  if (first != null && last != null) return '$first–$last';
  if (first != null) return '$first 开始';
  if (last != null) return '$last 结束';
  return null;
}

final _wholeThousandsFormat = NumberFormat('#,##0', 'en_US');

/// 将整数分格式化为人民币展示金额，保留符号与千分位（如 `¥1,234.56`、`-¥0.50`）。
String uiFormatYuanCents(int cents) {
  final negative = cents < 0;
  final abs = cents.abs();
  final whole = _wholeThousandsFormat.format(abs ~/ 100);
  final fraction = (abs % 100).toString().padLeft(2, '0');
  return '${negative ? '-' : ''}¥$whole.$fraction';
}

/// 课程号、课程代码、课序号、学期编码等教务内部编号，不向用户展示。
bool uiHiddenAcademicField(String label) {
  final key = label.replaceAll(RegExp(r'\s'), '').toLowerCase();
  return const {'课程号', '课程代码', '课程编号', '课程序号', '课序号', '课程id'}.contains(key);
}
