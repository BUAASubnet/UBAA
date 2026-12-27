import 'dart:math';
import 'dart:async';

/// 系统安全存储传输；测试注入不改变生产实现的安全边界。
abstract interface class SecureMaterialTransport {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// 原生异常只归约为稳定类别，不暴露密钥、凭据、平台路径或正文。
class SecureMaterialException implements Exception {
  const SecureMaterialException();
  @override
  String toString() => '系统安全存储暂不可用';
}

final class MaterialTransactionUnrecoverable extends SecureMaterialException {
  const MaterialTransactionUnrecoverable();
  @override
  String toString() => '无法确认本机账号数据的完整性，请保留应用数据并联系支持';
}

class SecureMaterialStore {
  SecureMaterialStore({
    required SecureMaterialTransport transport,
    this.configDirectory,
  }) : _transport = transport;
  final String? configDirectory;
  static Future<void> _tail = Future.value();
  static final _zoneKey = Object();
  static Object? _active;
  bool get isCoordinating =>
      _active != null && identical(_active, Zone.current[_zoneKey]);
  Future<T> coordinate<T>(Future<T> Function() action) async {
    if (isCoordinating) return action();
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    await previous;
    final owner = Object();
    _active = owner;
    try {
      return await runZoned(action, zoneValues: {_zoneKey: owner});
    } finally {
      _active = null;
      done.complete();
    }
  }

  Future<void> Function()? revokeAuthorization;
  final SecureMaterialTransport _transport;
  bool _available = false;
  bool get isAvailable => _available;
  static const _prefix = 'ubaa.material.v2.';

  static const _capabilityValue = 'probe-ok';

  /// 用专用非敏感键验证材料读取、写入和删除。
  Future<void> probe() async {
    final suffix = List.generate(
      16,
      (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final capabilityKey = '${_prefix}capability.$suffix';
    try {
      await coordinate(() async {
        await _transport.read(capabilityKey);
        try {
          await _transport.write(capabilityKey, _capabilityValue);
          if (await _transport.read(capabilityKey) != _capabilityValue) {
            throw const SecureMaterialException();
          }
          await _transport.delete(capabilityKey);
          if (await _transport.read(capabilityKey) != null) {
            throw const SecureMaterialException();
          }
          _available = true;
        } on Object {
          _available = false;
          try {
            await _transport.delete(capabilityKey);
          } on Exception {
            // 探测清理失败时保留原始主异常向上抛出。
          }
          rethrow;
        }
      });
    } on Object {
      _available = false;
    }
  }

  Future<String?> read(String key) => coordinate(() async {
    _validateKey(key);
    try {
      final value = await _transport.read('$_prefix$key');
      if (value != null && value.length > 65536) {
        throw const SecureMaterialException();
      }
      return value;
    } on Object {
      throw const SecureMaterialException();
    }
  });

  Future<void> write(String key, String value) => coordinate(() async {
    _validateKey(key);
    if (value.length > 65536) throw const SecureMaterialException();
    try {
      await _transport.write('$_prefix$key', value);
      // 原生 API 无错误返回仍需确认实际可读，防止权限/签名问题静默丢失。
      if (await _transport.read('$_prefix$key') != value) {
        throw const SecureMaterialException();
      }
    } on Object {
      throw const SecureMaterialException();
    }
  });

  Future<void> delete(String key) => coordinate(() async {
    _validateKey(key);
    try {
      await _transport.delete('$_prefix$key');
      if (await _transport.read('$_prefix$key') != null) {
        throw const SecureMaterialException();
      }
    } on Object {
      throw const SecureMaterialException();
    }
  });

  void _validateKey(String key) {
    if ((!_available) ||
        key.isEmpty ||
        key.length > 256 ||
        !RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(key)) {
      throw const SecureMaterialException();
    }
  }
}
