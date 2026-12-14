part of 'intent.dart';

typedef RecordActions = Map<int, Map<BridgeAiBusiness, RecordTarget>>;

// 只在本机上一轮的实际清单内定位。正数从首项计，负数从末项计。
int? _index(String? term, int length) {
  if (term == null) return length == 1 ? 0 : null;
  final position = int.tryParse(term, radix: 10);
  if (position == null || position == 0 || position.abs() > length) return null;
  return position > 0 ? position - 1 : length + position;
}

extension BusinessReference on RecordTurn {
  RecordTarget? takeRef(BridgeAiBusiness operation, String reference) {
    if (!current) return null;
    final actions = _refs[reference];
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

  RecordTarget? takeTarget(
    BridgeAiBusiness operation,
    Map<String, String> references,
  ) {
    if (!current || _taken || _cards.isNotEmpty) return null;
    _taken = true;
    final cardIndex = _index(references['previousCard'], _previous.length);
    if (cardIndex == null) return null;
    final item = _previous[cardIndex];
    if (item.card.unknown) return null;
    final row = _index(references['previousRow'], item.card.rows.length);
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
