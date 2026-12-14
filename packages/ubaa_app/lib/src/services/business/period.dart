import 'package:ubaa_domain/ubaa_domain.dart';

String? businessDate(String? raw) {
  if (raw == null) return null;
  final date = homeParseDate(raw);
  return date == null ? null : homeDateKey(date);
}

int? businessMinute(String? raw) {
  if (raw == null) return null;
  final m = RegExp(
    r'^(?:\d{4}-\d{1,2}-\d{1,2}[ T])?(\d{1,2}):(\d{2})(?::\d{2})?$',
  ).firstMatch(raw.trim());
  if (m == null) return null;
  final h = int.parse(m[1]!), min = int.parse(m[2]!);
  return h < 24 && min < 60 ? h * 60 + min : null;
}
