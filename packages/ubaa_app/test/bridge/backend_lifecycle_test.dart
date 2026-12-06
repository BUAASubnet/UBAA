import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/src/bridge/backend_lifecycle.dart';
import 'package:ubaa_app/src/bridge/context.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

void main() {
  test('关闭立即撤销诊断和账号访问，并等待客户端和日程释放', () async {
    final client = _Client();
    final agendaBackend = _AgendaBackend();
    final agenda = AgendaService(agendaBackend);
    await agenda.openAccount('合成账号');
    final context = BridgeContext(client);
    final lifecycle = BridgeBackendLifecycle(
      context,
      agenda: () => agenda,
      appService: null,
    );

    expect(
      await lifecycle.exportRawDiagnostics(),
      '{"enabled":true,"records":[]}',
    );
    lifecycle.endLocalSession();
    final close = lifecycle.dispose();
    expect(lifecycle.dispose(), same(close));
    expect(context.closed, isTrue);
    expect(agenda.accountId, isNull);
    expect(context.cache.generation, 1);
    lifecycle.endLocalSession();
    expect(client.endCalls, 1);
    expect(client.disposeCalls, 1);
    expect(jsonDecode(await lifecycle.exportRawDiagnostics()), {
      'enabled': false,
      'unavailable_reason': 'backend_closed',
      'records': [],
    });

    var closed = false;
    unawaited(close.then((_) => closed = true));
    client.disposed.complete();
    await agendaBackend.deactivating.future;
    expect(closed, isFalse);
    agendaBackend.deactivated.complete();
    await close;
    expect(closed, isTrue);
  });
}

class _Client implements BridgeClient {
  final disposed = Completer<void>();
  int disposeCalls = 0;
  int endCalls = 0;

  @override
  Future<String> exportRawDiagnostics() async =>
      '{"enabled":true,"records":[]}';

  @override
  void endLocalSession() => endCalls++;

  @override
  Future<void> dispose() {
    disposeCalls++;
    return disposed.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AgendaBackend implements AgendaBackend {
  final deactivating = Completer<void>();
  final deactivated = Completer<void>();
  bool _opened = false;

  @override
  Future<void> openAccount(String accountId) async {
    _opened = true;
  }

  @override
  Future<void> deactivate() async {
    if (!_opened) return;
    deactivating.complete();
    await deactivated.future;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
