import 'package:clock/clock.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart' show BridgeAiBusiness;
import 'package:ubaa_domain/ubaa_domain.dart';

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

int? businessMinute(String? raw) {
  if (raw == null) return null;
  final m = RegExp(
    r'^(?:\d{4}-\d{1,2}-\d{1,2}[ T])?(\d{1,2}):(\d{2})(?::\d{2})?$',
  ).firstMatch(raw.trim());
  if (m == null) return null;
  final h = int.parse(m[1]!), min = int.parse(m[2]!);
  return h < 24 && min < 60 ? h * 60 + min : null;
}

// 时刻仅从核实过的时段字段解析，不用于判定用户意图。
int? _userMinute(String raw, String? context) {
  final match = RegExp(
    r'^(上午|下午|晚上)?\s*(?:(\d{1,2})[:：](\d{2})|([零一二两三四五六七八九十\d]{1,3})点(?:(半)|(\d{1,2})分)?)$',
  ).firstMatch(raw);
  if (match == null) return null;
  final text = match[2] ?? match[4]!;
  final hour =
      int.tryParse(text) ??
      const {
        '零': 0,
        '一': 1,
        '两': 2,
        '二': 2,
        '三': 3,
        '四': 4,
        '五': 5,
        '六': 6,
        '七': 7,
        '八': 8,
        '九': 9,
        '十': 10,
        '十一': 11,
        '十二': 12,
      }[text];
  final minute = match[5] != null ? 30 : int.parse(match[3] ?? match[6] ?? '0');
  if (hour == null || hour >= 24 || minute >= 60) return null;
  final phase = match[1] ?? context;
  if (phase == '上午' && hour > 12) return null;
  if (phase != null && phase != '上午' && hour == 0) return null;
  if (phase == null && match[4] != null && hour < 7) return null;
  return (phase != null && phase != '上午' && hour < 12 ? hour + 12 : hour) * 60 +
      minute;
}

({int from, int to, int? end})? businessWindow(String raw) {
  final range = const {'上午': (0, 12), '下午': (12, 18), '晚上': (18, 24)}[raw];
  if (range != null) return (from: range.$1 * 60, to: range.$2 * 60, end: null);
  final parts = raw.split(RegExp(r'\s*[-–—至到]\s*'));
  final phase = RegExp(r'^(上午|下午|晚上)').firstMatch(parts.first)?[0];
  final from = _userMinute(parts.first, null);
  if (from == null || parts.length > 2) return null;
  final end = parts.length == 2 ? _userMinute(parts.last, phase) : null;
  if (parts.length == 2 && (end == null || end <= from)) return null;
  return (from: from, to: from + 1, end: end);
}

typedef VenueSpan = ({int from, int end});

List<VenueSpan>? venueSpans(String raw) {
  final result = <VenueSpan>[];
  for (final text in raw.split(RegExp(r'\s*(?:、|，|,|和|及|与)\s*'))) {
    final window = businessWindow(text);
    if (window == null || window.end == null) return null;
    result.add((from: window.from, end: window.end!));
  }
  result.sort((a, b) => a.from.compareTo(b.from));
  for (var i = 1; i < result.length; i++) {
    if (result[i].from < result[i - 1].end) return null;
  }
  return result;
}

bool validBusinessPeriod(String period, BridgeAiBusiness op) =>
    businessWindow(period) != null ||
    const {
          BridgeAiBusiness.hangzhouReserve,
          BridgeAiBusiness.hangzhouCancel,
          BridgeAiBusiness.bookingCancel,
        }.contains(op) &&
        venueSpans(period) != null;

// 订单可只有总起止。若校方另列具体时段，连续委托不能覆盖其中的空档。
List<VenueSpan> _joined(List<VenueSpan> spans) {
  final joined = <VenueSpan>[];
  for (final span in spans) {
    if (joined.isNotEmpty && joined.last.end == span.from) {
      final last = joined.removeLast();
      joined.add((from: last.from, end: span.end));
    } else {
      joined.add(span);
    }
  }
  return joined;
}

bool orderCovers(List<VenueSpan> wanted, CgyyOrderPresentation order) {
  final start = businessMinute(order.reservationStartDate),
      end = businessMinute(order.reservationEndDate);
  if (start != wanted.first.from || end != wanted.last.end) return false;
  final detail = order.reservationDateDetail?.trim() ?? '';
  final expected = _joined(wanted);
  if (!detail.contains(':')) return expected.length == 1;
  final stamp = RegExp(r'^\d{4}-\d{1,2}-\d{1,2}\s+').firstMatch(detail);
  if (stamp != null &&
      businessDate(stamp[0]!.trim()) !=
          businessDate(order.reservationDate ?? order.reservationStartDate))
    return false;
  final body = detail.substring(stamp?.end ?? 0);
  final ranges = venueSpans(body);
  if (ranges == null) return false;
  final actual = _joined(ranges);
  return expected.length == actual.length &&
      expected.indexed.every((e) => actual[e.$1] == e.$2);
}
