import 'dart:async';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PanicException;
import 'package:ubaa_bindings/ubaa_bindings.dart';
import 'package:ubaa_app/domain.dart';

import '../../bridge_exceptions.dart';
import '../../support/mapping.dart' show bridgeMapError;

/// 研讨室密码锁短期显示会话：租约由 Rust 端托管，取消或释放时清零敏感字段。
final class BridgeLockDisplaySession implements CgyyLockDisplaySession {
  BridgeLockDisplaySession(this._client, this._lease);

  final BridgeClient _client;
  final BridgeCgyyLockDisplayLease _lease;
  final _cancelled = StreamController<void>.broadcast(sync: true);
  bool _closed = false;
  CgyyLockDisplay? _last;

  @override
  Stream<void> get cancelled => _cancelled.stream;

  @override
  Future<CgyyLockDisplay> read() async {
    if (_closed) throw const BackendException(UbaaErrorCode.invalidInput);
    _last?.release();
    _last = null;
    final BridgeCgyyLockDisplay value;
    try {
      value = await _client.readCgyyLockDisplay(lease: _lease);
    } on BridgeError catch (error, stack) {
      Error.throwWithStackTrace(bridgeMapError(error), stack);
    } on PanicException catch (_, stack) {
      Error.throwWithStackTrace(
        const BackendException(
          UbaaErrorCode.internalError,
          kind: UbaaErrorKind.internal,
          retryable: false,
        ),
        stack,
      );
    }
    if (_closed) throw const BackendException(UbaaErrorCode.invalidInput);
    return _last = CgyyLockDisplay(
      code: value.code,
      dueDate: value.dueDate,
      reservationReference: value.reservationReference,
      venueName: value.venueName,
      siteName: value.siteName,
      spaceName: value.spaceName,
      orderName: value.orderName,
      reservationDate: value.reservationDate,
      reservationDateDetail: value.reservationDateDetail,
      reservationStartDate: value.reservationStartDate,
      reservationEndDate: value.reservationEndDate,
    );
  }

  @override
  void cancel() {
    if (_closed) return;
    _closed = true;
    _lease.cancel();
    _last?.release();
    _last = null;
    _cancelled.add(null);
    unawaited(_cancelled.close());
  }
}
