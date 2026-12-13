import 'package:ubaa_bindings/ubaa_bindings.dart' show BridgeAiBusiness;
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

/// 单一时刻和精确起止用于匹配原订单；双点号表示允许的开始时间范围，右端不含。
({int from, int to, int? end})? businessWindow(String raw) {
  final interval = raw.contains('..');
  final parts = raw.split(interval ? '..' : '-');
  final from = businessMinute(parts.first);
  if (from == null || parts.length > 2) return null;
  if (parts.length == 1) return (from: from, to: from + 1, end: null);
  final end = parts.last == '24:00' ? 1440 : businessMinute(parts.last);
  if (end == null || end <= from) return null;
  return interval
      ? (from: from, to: end, end: null)
      : (from: from, to: from + 1, end: end);
}

typedef VenueSpan = ({int from, int end});

List<VenueSpan>? venueSpans(String raw) {
  final result = <VenueSpan>[];
  for (final text in raw.split(',')) {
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
