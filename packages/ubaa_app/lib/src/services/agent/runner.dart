import 'dart:async';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'host_resources.dart';

typedef AgentHostHandler =
    Future<BridgeAgentReply> Function(
      BridgeAgentHostCall,
      AgentHostResourceStore,
      Future<bool> Function(),
    );
typedef AgentInteraction =
    Future<BridgeAgentReply> Function(BridgeAgentNeed, AgentHostResourceStore);

final class AgentTurnRunner {
  AgentTurnRunner(
    this.session, {
    required this.valid,
    required this.onEvent,
    required this.interact,
    required this.host,
    this.reauth,
  });
  final BridgeAgentSession session;
  final Future<bool> Function() valid;
  final void Function(BridgeAgentEvent) onEvent;
  final AgentInteraction interact;
  final AgentHostHandler host;
  final Future<bool> Function(BridgeAgentTicket)? reauth;
  AgentHostResourceStore? _resources;
  BigInt? _turnId;
  Completer<void>? _stop;

  Future<void> cancel({bool supersede = false}) async {
    final id = _turnId;
    if (_resources == null) return;
    _release();
    if (supersede || id == null) {
      await session.supersedeTurn();
    } else {
      await session.cancelTurn(turnId: id);
    }
  }

  void _release() {
    _stop?.complete();
    _stop = null;
    _resources?.close();
    _resources = null;
    _turnId = null;
  }

  Future<void> run(Stream<BridgeAgentEvent> Function() start) async {
    if (_resources != null) throw StateError('请先结束当前轮次');
    final resources = _resources = AgentHostResourceStore();
    final stop = _stop = Completer<void>();
    bool current() => identical(_resources, resources);
    try {
      if (!await valid() || !current()) return;
      await for (final event in start()) {
        if (!current()) break;
        _turnId ??= event.turnId;
        if (event.turnId != _turnId) continue;
        if (event.kind != BridgeAgentEventKind.need) {
          onEvent(event);
          if (event.kind == BridgeAgentEventKind.finished) break;
          continue;
        }
        final need = event.need!;
        if (need.ticket.turnId != _turnId) continue;
        final accepted = await Future.any([
          _reply(need, resources),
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

  Future<bool> _reply(
    BridgeAgentNeed need,
    AgentHostResourceStore resources,
  ) async {
    bool current() => identical(resources, _resources);
    Future<bool> check() async => current() && await valid() && current();
    final BridgeAgentReply reply;
    switch (need.kind) {
      case BridgeAgentNeedKind.permission:
      case BridgeAgentNeedKind.confirm:
      case BridgeAgentNeedKind.hostInput:
        reply = await interact(need, resources);
        if (need.kind == BridgeAgentNeedKind.hostInput && !await check()) {
          return false;
        }
      case BridgeAgentNeedKind.hostCall:
        final call = need.call!;
        if (!await check()) return false;
        reply = await host(call, resources, check);
        if (call.kind == BridgeAgentHostKind.read && !await check()) {
          return false;
        }
      case BridgeAgentNeedKind.reauth:
        return await reauth?.call(need.ticket) ?? false;
    }
    return current() &&
        await session.replyInteraction(ticket: need.ticket, reply: reply);
  }
}
