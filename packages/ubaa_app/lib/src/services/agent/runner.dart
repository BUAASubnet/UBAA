import 'dart:async';
import 'package:ubaa_bindings/ubaa_bindings.dart';

import 'decoded_events.dart';

typedef AgentInteraction = Future<BridgeAgentReply> Function(DecodedAgentNeed);

final class AgentTurnRunner {
  AgentTurnRunner(
    this.session, {
    required this.valid,
    required this.onEvent,
    required this.interact,
    this.reauth,
    this.trackStop,
  });
  final BridgeAgentSession session;
  final Future<bool> Function() valid;
  final void Function(DecodedAgentEvent) onEvent;
  final AgentInteraction interact;
  final Future<bool> Function(BridgeAgentTicket)? reauth;
  int? _turnId;
  Completer<void>? _stop;

  final Future<void> Function(Future<void>)? trackStop;
  Future<void>? _stopping;
  Future<void> cancel({bool supersede = false}) {
    if (_stop == null) return _stopping ?? Future.value();
    final id = _turnId;
    _release();
    final stop = _cancel(id, supersede);
    return _stopping = trackStop?.call(stop) ?? stop;
  }

  Future<void> _cancel(int? id, bool supersede) async {
    final change = supersede || id == null
        ? await session.supersedeTurn()
        : await session.cancelTurn(turnId: id);
    if (change != null) {
      onEvent(AgentDataChangedEvent(id ?? 0, [change]));
    }
  }

  void _release() {
    _stop?.complete();
    _stop = null;
    _turnId = null;
  }

  Future<void> run(Stream<BridgeAgentEvent> Function() start) async {
    if (_stop != null) throw StateError('请先结束当前轮次');
    final stop = _stop = Completer<void>();
    bool current() => identical(_stop, stop);
    try {
      if (!await valid() || !current()) return;
      await for (final raw in start()) {
        if (!current()) break;
        final event = decodeAgentEvent(raw);
        _turnId ??= event.turnId;
        if (event.turnId != _turnId) continue;
        if (event is! AgentNeedEvent) {
          onEvent(event);
          if (event is AgentFinishedEvent) break;
          continue;
        }
        final need = event.need;
        if (need.ticket.turnId != _turnId) continue;
        final accepted = await Future.any([
          _reply(need, current),
          stop.future.then((_) => false),
        ]);
        if (!accepted) {
          if (current()) await cancel();
          break;
        }
      }
    } catch (_) {
      if (current()) await cancel();
      rethrow;
    } finally {
      if (current()) _release();
    }
  }

  Future<bool> _reply(DecodedAgentNeed need, bool Function() current) async {
    if (need is NeedReauth) {
      return await reauth?.call(need.ticket) ?? false;
    }
    if (!current() || !await valid() || !current()) return false;
    final reply = await interact(need);
    if (!current() || !await valid()) return false;
    return current() &&
        await session.replyInteraction(ticket: need.ticket, reply: reply);
  }
}
