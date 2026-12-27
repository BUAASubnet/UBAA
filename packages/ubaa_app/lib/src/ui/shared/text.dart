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
