import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as paths;
import 'package:path_provider/path_provider.dart';

final _privateDirectory = PrivateConfigDirectory();
String? _desktopDirectory;
void useDesktopConfigDirectory(String directory) {
  if (!paths.isAbsolute(directory)) {
    throw const FileSystemException('应用私有目录暂不可用');
  }
  _desktopDirectory = directory;
}

String defaultConfigDirectory() =>
    _desktopDirectory ?? _privateDirectory.resolve();
Future<void> initializePrivateDirectory() async {
  if (_desktopDirectory == null) await _privateDirectory.initialize();
}

/// 系统插件取得目录；Android 独立薄通道仅补 noBackupFilesDir。
final class PrivateConfigDirectory {
  PrivateConfigDirectory({
    Map<String, String>? environment,
    String? operatingSystem,
    MethodChannel? channel,
    Future<Directory> Function()? supportDirectory,
  }) : environment = environment ?? Platform.environment,
       operatingSystem = operatingSystem ?? Platform.operatingSystem,
       channel =
           channel ?? const MethodChannel('cn.edu.buaa.ubaa/private-paths'),
       _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;
  final Map<String, String> environment;
  final String operatingSystem;
  final MethodChannel channel;
  final Future<Directory> Function() _supportDirectory;
  String? _native;
  Future<void>? _initializing;
  Future<void> initialize() => _initializing ??= _initialize();
  Future<void> _initialize() async {
    if (_configured != null) {
      resolve();
      return;
    }
    try {
      final path = switch (operatingSystem) {
        'android' => await channel.invokeMethod<String>('configDirectory'),
        'ios' || 'ohos' => paths.join((await _supportDirectory()).path, 'UBAA'),
        _ => throw const FileSystemException(),
      };
      if (path == null || path.isEmpty || !paths.isAbsolute(path))
        throw const FileSystemException();
      _native = path;
    } on Object {
      throw const FileSystemException('应用私有目录暂不可用');
    }
  }

  String? get _configured {
    final value = environment['UBAA_CONFIG_DIR']?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  String resolve() {
    final path = _configured ?? _native;
    if (path == null || !paths.isAbsolute(path))
      throw const FileSystemException('请先初始化应用私有目录');
    return path;
  }
}

/// 材料协调独立于业务数据目录覆盖；移动端采用原生应用私有目录。
Future<Directory> mobileMaterialCoordinationDirectory() async {
  final native = PrivateConfigDirectory(environment: const {});
  await native.initialize();
  return Directory('${native.resolve()}/material_coordination_v1');
}
