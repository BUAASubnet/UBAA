import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'material/secure_material_core.dart' as core;
import 'material/secure_material_core.dart' show SecureMaterialTransport;
import 'material/material_coordination.dart';
import 'paths.dart';
export 'material/secure_material_core.dart' hide SecureMaterialStore;
export 'material/material_credentials.dart';
export 'material/material_coordination.dart';

/// Flutter 生产适配；纯 Dart 消费者从 shared_accounts.dart 注入安全传输。
final class SecureMaterialStore extends core.SecureMaterialStore {
  SecureMaterialStore({
    SecureMaterialTransport? transport,
    MaterialCoordinator? coordinator,
  }) : super(
         transport: transport ?? const PlatformSecureMaterialTransport(),
         probeMutation: switch (transport) {
           PlatformSecureMaterialTransport(:final operatingSystem) =>
             _platformProbeMutation(
               operatingSystem ?? Platform.operatingSystem,
             ),
           null => _platformProbeMutation(Platform.operatingSystem),
           _ => MaterialMutation.probe,
         },
         coordinator:
             coordinator ??
             MaterialCoordinator.resolving(mobileMaterialCoordinationDirectory),
       );

  static MaterialMutation? _platformProbeMutation(String operatingSystem) =>
      switch (operatingSystem) {
        'android' => null,
        _ => MaterialMutation.probe,
      };
}

/// 移动端使用flutter_secure_storage插件合同；OHOS由宿主注册对应插件。
final class PlatformSecureMaterialTransport implements SecureMaterialTransport {
  const PlatformSecureMaterialTransport({this.operatingSystem});
  final String? operatingSystem;
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(
      resetOnError: true,
      migrateOnAlgorithmChange: true,
    ),
    iOptions: IOSOptions(
      accessibility: KeychainAccessibility.first_unlock_this_device,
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
    'android' || 'ios' => false,
    _ => throw const core.SecureMaterialException(),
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
}
