import 'dart:io';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as paths;
import 'package:path_provider/path_provider.dart';

final _privateDirectory = PrivateConfigDirectory();

String defaultConfigDirectory() => _privateDirectory.resolve();
Future<void> initializePrivateDirectory() => _privateDirectory.initialize();

Future<Directory> mailTemporaryDirectory({Directory? root}) async => Directory(
  paths.join((root ?? await getTemporaryDirectory()).path, 'ubaa-mail'),
);

Future<Directory> createMailTemporaryDirectory({Directory? root}) async {
  final directory = await mailTemporaryDirectory(root: root);
  return directory.create(recursive: true);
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
        'ios' ||
        'ohos' ||
        'windows' => paths.join((await _supportDirectory()).path, 'UBAA'),
        'macos' => await _resolveMacosDirectory(),
        'linux' => await _resolveLinuxDirectory(),
        _ => throw const FileSystemException(),
      };
      if (path == null || path.isEmpty || !paths.isAbsolute(path)) {
        throw const FileSystemException();
      }
      _native = path;
    } on Object {
      throw const FileSystemException('应用私有目录暂不可用');
    }
  }

  Future<String> _resolveMacosDirectory() async {
    final support = (await _supportDirectory()).path;
    final current = paths.join(support, 'UBAA');
    final home = paths.dirname(paths.dirname(paths.dirname(support)));
    final legacy = paths.join(
      home,
      'Library',
      'Containers',
      'cn.edu.ubaa',
      'Data',
      'Library',
      'Application Support',
      'cn.edu.ubaa',
      'UBAA',
    );
    return !Directory(current).existsSync() && Directory(legacy).existsSync()
        ? legacy
        : current;
  }

  Future<String> _resolveLinuxDirectory() async {
    final dataHome = paths.dirname((await _supportDirectory()).path);
    final current = paths.join(dataHome, 'cn.edu.ubaa', 'UBAA');
    final legacy = paths.join(dataHome, 'ubaa_flutter', 'UBAA');
    return !Directory(current).existsSync() && Directory(legacy).existsSync()
        ? legacy
        : current;
  }

  String? get _configured {
    final value = environment['UBAA_CONFIG_DIR']?.trim();
    return value == null || value.isEmpty ? null : value;
  }

  String resolve() {
    final path = _configured ?? _native;
    if (path == null || !paths.isAbsolute(path)) {
      throw const FileSystemException('请先初始化应用私有目录');
    }
    return path;
  }
}
