part of 'intent.dart';

typedef RecordActions = Map<int, Map<BridgeAiBusiness, RecordTarget>>;

// 序号从本人原文直接计算，不能接收模型换算的数字或业务编号。
final _digits = RegExp(r'[0-9零〇一二两三四五六七八九十百]+');
int? _number(String raw) {
  final decimal = int.tryParse(raw);
  if (decimal != null) return decimal;
  const digits = '零一二三四五六七八九';
  int? digit(String s) {
    final n = digits.indexOf(s.replaceAll('两', '二'));
    return s.length == 1 && n > 0 ? n : null;
  }

  final parts = raw.split('十');
  if (parts.length == 1) return digit(raw);
  if (parts.length != 2) return null;
  final tens = parts.first.isEmpty ? 1 : digit(parts.first);
  final units = parts.last.isEmpty ? 0 : digit(parts.last);
  return tens == null || units == null ? null : tens * 10 + units;
}

int? _index(String prompt, String? term, int length) {
  if (term == null) return length == 1 ? 0 : null;
  final token = _digits.allMatches(term).singleOrNull;
  if (token == null || prompt.split(term).length != 2) return null;
  final start = prompt.indexOf(term);
  final position = start + token.start;
  if (!_digits
      .allMatches(prompt)
      .any((m) => m.start == position && m.end == start + token.end))
    return null;
  final number = _number(token[0]!);
  if (number == null || number <= 0 || number > length) return null;
  final lead = prompt.substring(0, position).replaceAll(RegExp(r'\s+'), '');
  if (lead.endsWith('最后')) return number == 1 ? length - 1 : null;
  return RegExp(r'倒数第?$').hasMatch(lead) ? length - number : number - 1;
}

extension BusinessReference on RecordTurn {
  RecordTarget? takeTarget(
    BridgeAiBusiness operation,
    String prompt,
    Map<String, String> references,
  ) {
    if (!current || _taken || _cards.isNotEmpty) return null;
    _taken = true;
    final cardIndex = _index(
      prompt,
      references['previousCard'],
      _previous.length,
    );
    if (cardIndex == null) return null;
    final item = _previous[cardIndex];
    if (item.card.unknown) return null;
    final row = _index(
      prompt,
      references['previousRow'],
      item.card.rows.length,
    );
    if (row == null) return null;
    final actions = item.actions[row];
    if (actions == null) return null;
    final target = operation == BridgeAiBusiness.bookingCancel
        ? actions.values
              .where(
                (t) => const {
                  BridgeAiBusiness.seatCancel,
                  BridgeAiBusiness.venueCancel,
                  BridgeAiBusiness.hangzhouCancel,
                }.contains(t.operation),
              )
              .singleOrNull
        : actions[operation];
    if (target == null || !target.current()) return null;
    return RecordTarget(
      target.operation,
      target.key,
      () => current && target.current(),
      target.recheck,
    );
  }
}
