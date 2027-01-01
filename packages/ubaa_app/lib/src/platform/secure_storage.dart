import 'dart:io';
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter/services.dart';

/// 系统安全存储传输；测试注入不改变生产实现的安全边界。
abstract interface class SecureStorageTransport {
  Future<Map<String, String>> readAll();
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// 原生异常只归约为稳定类别，不暴露密钥、凭据、平台路径或正文。
class SecureMaterialException implements Exception {
  const SecureMaterialException();

  /// 是否为系统安全存储/传输层不可用（区别于本机载荷格式损坏或账号会话代次冲突）。
  bool get isStorageUnavailable =>
      this is! LocalAccountConflict && this is! SecureMaterialDataException;

  @override
  String toString() => '系统安全存储暂不可用';
}

/// 载荷解码或字段校验失败（安全存储本身可用，不应降级为纯内存临时模式）。
final class SecureMaterialDataException extends SecureMaterialException {
  const SecureMaterialDataException();
  @override
  String toString() => '本机安全数据格式无效';
}

final class LocalAccountConflict extends SecureMaterialException {
  const LocalAccountConflict();
  @override
  String toString() => '本机账号状态已变化';
}

final class SecureStorage {
  SecureStorage({SecureStorageTransport? transport})
    : _transport = transport ?? const PlatformSecureStorageTransport();
  final SecureStorageTransport _transport;
  static const prefix = 'ubaa.material.v3.';
  Future<T> _call<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on PlatformException catch (error) {
      if (Platform.isAndroid &&
          RegExp(
            'decrypt|BadPadding|KeyPermanentlyInvalidated|Key mismatch|AEADBadTag|InvalidKey|migration failed',
            caseSensitive: false,
          ).hasMatch('${error.message} ${error.details}')) {
        throw const AndroidKeyInvalidated();
      }
      throw const SecureMaterialException();
    } on Object {
      throw const SecureMaterialException();
    }
  }

  Future<String?> read(String key) =>
      _call(() => _transport.read('$prefix$key'));
  Future<void> write(String key, String value) async {
    if (utf8.encode(value).length > 65536 && key != 'v2_handoff') {
      throw const SecureMaterialDataException();
    }
    await _call(() => _transport.write('$prefix$key', value));
  }

  Future<void> delete(String key) =>
      _call(() => _transport.delete('$prefix$key'));
  Future<Map<String, String>> readAll() => _call(_transport.readAll);
  Future<void> deleteLegacy(String key) {
    if (!key.startsWith('ubaa.material.v2.')) {
      throw ArgumentError('非旧版材料');
    }
    return _call(() => _transport.delete(key));
  }
}

final class AndroidKeyInvalidated extends SecureMaterialException {
  const AndroidKeyInvalidated();
}

/// 全平台统一使用 flutter_secure_storage 插件合同；OHOS 由宿主注册对应插件。
final class PlatformSecureStorageTransport implements SecureStorageTransport {
  const PlatformSecureStorageTransport({this.operatingSystem});
  final String? operatingSystem;
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      resetOnError: false,
      migrateOnAlgorithmChange: true,
    ),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
    ),
    mOptions: MacOsOptions(
      usesDataProtectionKeychain: false,
      accessibility: null,
    ),
  );
  // 官方门面尚未识别OHOS；沿其公开平台接口调用同一插件通道，不自建通道。
  static const _ohosOptions = <String, String>{
    'resetOnError': 'false',
    'ohosKeyCipherAlgorithm': 'RSA_ECB_OAEPwithSHA_256andMGF1Padding',
    'ohosStorageCipherAlgorithm': 'AES_GCM_NoPadding',
  };
  bool get _isOhos => switch (operatingSystem ?? Platform.operatingSystem) {
    'ohos' => true,
    'android' || 'ios' || 'macos' || 'windows' || 'linux' => false,
    _ => throw const SecureMaterialException(),
  };

  @override
  Future<String?> read(String key) => _isOhos
      ? FlutterSecureStoragePlatform.instance.read(
          key: key,
          options: _ohosOptions,
        )
      : _storage.read(key: key);
  @override
  Future<void> write(String key, String value) => _isOhos
      ? FlutterSecureStoragePlatform.instance.write(
          key: key,
          value: value,
          options: _ohosOptions,
        )
      : _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _isOhos
      ? FlutterSecureStoragePlatform.instance.delete(
          key: key,
          options: _ohosOptions,
        )
      : _storage.delete(key: key);

  @override
  Future<Map<String, String>> readAll() => _isOhos
      ? FlutterSecureStoragePlatform.instance.readAll(options: _ohosOptions)
      : _storage.readAll();

  /// 仅限 Android 登录页确认丢弃不可解密的本机材料后调用。
  static Future<void> resetConfirmedAndroidStorage() async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('仅 Android 可重置');
    }
    await _storage.deleteAll(
      aOptions: const AndroidOptions(
        resetOnError: true,
        migrateOnAlgorithmChange: true,
      ),
    );
  }
}
