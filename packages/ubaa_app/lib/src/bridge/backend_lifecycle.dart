import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

import '../backend.dart' show BackendException;
import 'auth/session.dart' show bridgeDispose;
import 'auth/shared_logout.dart';
import 'cache/lifecycle.dart' show bridgeOfflineSerial;
import 'context.dart';

/// 协调共享账号切换与后端关闭时日程、本机缓存和 Core 句柄的释放顺序。
final class BridgeBackendLifecycle {
  BridgeBackendLifecycle(
    this._context, {
    required AgendaService Function() agenda,
    required BridgeAppService? appService,
  }) : _agenda = agenda,
       _appService = appService;

  final BridgeContext _context;
  final AgendaService Function() _agenda;
  final BridgeAppService? _appService;
  Future<void>? _closing;

  Future<void> bindSharedAccount(
    SharedAccountBinding binding,
    BridgeClient Function() client,
  ) async {
    void check() {
      if (_context.closed)
        throw const BackendException(
          UbaaErrorCode.operationConflict,
          clientDisposed: true,
        );
    }

    check();
    if (binding.isRevocation)
      throw const BackendException(UbaaErrorCode.invalidInput);
    await binding.validate();
    check();
    final agenda = _agenda();
    final reopen = agenda.accountId != null;
    final closing = agenda.close();
    final agendaGeneration = agenda.accountGeneration;
    await closing;
    check();
    _context.cache.generation++;
    await _context.cache.tail;
    check();
    final native = await BridgeSharedAccount.capture(
      directory: binding.directory,
      generation: BigInt.from(binding.generation),
      retainSession: binding.snapshot.state.canRestore,
    );
    var adopted = false;
    try {
      check();
      await client().bindSharedAccount(
        scope: native,
        expectedDiagnosticsUsername: binding.account.username,
      );
      check();
      await binding.validate();
      check();
      final oldCache = _context.cache.handle;
      BridgeOfflineCache? nextCache;
      if (oldCache != null &&
          _context.cache.account?.id == binding.account.id) {
        nextCache = await oldCache.withSharedAccount(scope: native);
        if (_context.closed) {
          nextCache.dispose();
          check();
        }
      } else if (oldCache != null) {
        await oldCache.close();
        check();
        _context.cache.account = null;
        _context.cache.targetAccountId = null;
      }
      final oldNative = _context.nativeAccount;
      _context.sharedAccount = binding;
      _context.nativeAccount = native;
      _context.cache.handle = nextCache;
      adopted = true;
      oldCache?.dispose();
      oldNative?.dispose();
      if (reopen && agenda.accountGeneration == agendaGeneration)
        await agenda.openAccount(binding.account.id);
    } finally {
      if (!adopted) native.dispose();
    }
  }

  Future<void> logoutSharedAccount(
    SharedAccountBinding revoked, {
    required bool clearCache,
    required void Function() clearAppServiceAccount,
  }) async {
    clearAppServiceAccount();
    await _agenda().close();
    return bridgeSharedLogout(_context, revoked, clearCache: clearCache);
  }

  String exportRawDiagnostics() => _context.closed
      ? '{"enabled":false,"unavailable_reason":"backend_closed","records":[]}'
      : _context.client.exportRawDiagnostics();

  void endLocalSession() {
    if (!_context.closed) _context.client.endLocalSession();
  }

  Future<void> deactivateOfflineAccount() {
    _context.cache.generation++;
    return bridgeOfflineSerial(_context, () async {
      if (_context.sharedAccount == null)
        await _context.cache.handle?.deactivate();
      _context.cache.targetAccountId = null;
    });
  }

  Future<void> clearOfflineAccount({required String accountId}) {
    _context.cache.generation++;
    _context.cache.targetAccountId = null;
    return bridgeOfflineSerial(_context, () async {
      final handle = _context.cache.handle;
      if (handle == null || _context.cache.account?.id != accountId) {
        throw const BackendException(
          UbaaErrorCode.internalError,
          cacheFailure: CacheMaintenanceFailure.unavailable,
        );
      }
      await handle.clear();
      _context.cache.handle = null;
      _context.cache.account = null;
    });
  }

  Future<void> dispose() {
    if (_closing != null) return _closing!;
    _context.closed = true;
    _appService?.dispose();
    _context.cache.generation++;
    _context.cache.targetAccountId = null;
    final agendaClosed = _agenda().dispose();
    final clientClosed = bridgeDispose(_context);
    final cacheClosed = bridgeOfflineSerial(_context, () async {
      await _context.cache.handle?.close();
      _context.cache.handle?.dispose();
      _context.cache.handle = null;
      _context.cache.account = null;
      _context.nativeAccount?.dispose();
      _context.nativeAccount = null;
    });
    return _closing = Future.wait([
      agendaClosed,
      clientClosed,
      cacheClosed,
    ]).then((_) {});
  }
}
