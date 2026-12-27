import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as paths;
import 'package:path_provider/path_provider.dart';

enum AppInstallOutcome {
  succeeded,
  permissionRequired,
  invalidPackage,
  aborted,
  incompatible,
  storage,
  failed,
  launchedAndExit,
  openedExternal,
}

typedef AppInstallResult = ({AppInstallOutcome outcome, String? message});

final class AppUpdateEnvironment {
  const AppUpdateEnvironment({
    required this.supportedAbis,
    required this.cacheDir,
    this.availableBytes,
    required this.unmeteredNetwork,
    required this.batteryLow,
    this.canRequestPackageInstalls = true,
    this.currentVersionCode,
  });
  final List<String> supportedAbis;
  final String cacheDir;
  final int? availableBytes;
  final bool unmeteredNetwork;
  final bool batteryLow;
  final bool canRequestPackageInstalls;
  final int? currentVersionCode;
}

abstract interface class AppUpdatePlatform {
  String get operatingSystem;
  Future<AppUpdateEnvironment> environment();
  Future<bool> openUnknownAppSourcesSettings();
  Future<AppInstallResult> installPackage(String path, int expectedBuild);
  Future<bool> checkStoreUpdate();
  Future<bool> showStoreUpdateDialog();
  Future<bool> openStoreCard(Uri? url);
  Future<void> cleanupStalePackages(String cacheDir, String currentVersion);
}

final class NativeAppUpdatePlatform implements AppUpdatePlatform {
  NativeAppUpdatePlatform({
    String? operatingSystem,
    Future<Directory> Function()? supportDirectory,
    Future<void> Function(String, List<String>)? launchDetached,
  }) : operatingSystem = operatingSystem ?? Platform.operatingSystem,
       _supportDirectory = supportDirectory ?? getApplicationSupportDirectory,
       _launch = launchDetached ?? _start;

  static const _channel = MethodChannel('cn.edu.buaa.ubaa/app-update');
  @override
  final String operatingSystem;
  final Future<Directory> Function() _supportDirectory;
  final Future<void> Function(String, List<String>) _launch;

  static Future<void> _start(String command, List<String> args) async {
    await Process.start(command, args, mode: ProcessStartMode.detached);
  }

  @override
  Future<AppUpdateEnvironment> environment() async {
    if (operatingSystem == 'android') {
      final data = await _channel.invokeMapMethod<String, Object?>(
        'environment',
      );
      if (data == null) throw StateError('无法读取设备信息');
      return AppUpdateEnvironment(
        supportedAbis: List<String>.from(data['supportedAbis'] as List),
        cacheDir: data['cacheDir'] as String,
        availableBytes: data['availableBytes'] as int?,
        unmeteredNetwork: data['unmeteredNetwork'] as bool,
        batteryLow: data['batteryLow'] as bool,
        canRequestPackageInstalls: data['canRequestPackageInstalls'] as bool,
        currentVersionCode: data['currentVersionCode'] as int?,
      );
    }
    final abi = switch (operatingSystem) {
      'windows' => 'x64',
      'macos' || 'linux' => switch (Platform.version) {
        final version when version.contains('_arm64') => 'arm64',
        final version when version.contains('_x64') => 'x86_64',
        _ => throw UnsupportedError('当前处理器没有匹配的安装包'),
      },
      _ => throw UnsupportedError('当前平台仅支持商店更新'),
    };
    final dir = Directory(
      paths.join((await _supportDirectory()).path, 'UBAA', 'updates'),
    );
    await dir.create(recursive: true);
    return AppUpdateEnvironment(
      supportedAbis: [abi],
      cacheDir: dir.path,
      unmeteredNetwork: true,
      batteryLow: false,
    );
  }

  Future<bool> _invoke(String method, [Map<String, String>? args]) async {
    try {
      return await _channel.invokeMethod<bool>(method, args) ?? false;
    } on Exception {
      return false;
    }
  }

  @override
  Future<bool> openUnknownAppSourcesSettings() async =>
      operatingSystem == 'android' &&
      await _invoke('openUnknownAppSourcesSettings');
  @override
  Future<bool> checkStoreUpdate() async =>
      operatingSystem == 'ohos' && await _invoke('checkStoreUpdate');
  @override
  Future<bool> showStoreUpdateDialog() async =>
      operatingSystem == 'ohos' && await _invoke('showStoreUpdateDialog');
  @override
  Future<bool> openStoreCard(Uri? url) async {
    if (operatingSystem == 'ohos') return _invoke('openStoreCard');
    if (operatingSystem != 'ios' ||
        url == null ||
        !url.isScheme('https') ||
        url.host != 'apps.apple.com') {
      return false;
    }
    final id = RegExp(r'/id([0-9]+)/?$').firstMatch(url.path)?.group(1);
    if (id == null) return false;
    return _invoke('openStoreCard', {'appStoreId': id});
  }

  @override
  Future<AppInstallResult> installPackage(
    String path,
    int expectedBuild,
  ) async {
    const failure = (outcome: AppInstallOutcome.failed, message: '无法启动安装程序');
    try {
      if (operatingSystem == 'android') {
        final result = await _channel.invokeMapMethod<String, String>(
          'installApk',
          {'path': path, 'expectedVersionCode': expectedBuild},
        );
        final outcome = switch (result?['status']) {
          'succeeded' => AppInstallOutcome.succeeded,
          'permission_required' => AppInstallOutcome.permissionRequired,
          'aborted' => AppInstallOutcome.aborted,
          'invalid_package' => AppInstallOutcome.invalidPackage,
          'incompatible' => AppInstallOutcome.incompatible,
          'storage' => AppInstallOutcome.storage,
          _ => AppInstallOutcome.failed,
        };
        return (outcome: outcome, message: result?['message']);
      }
      final file = File(path);
      if (!await file.exists()) {
        return (
          outcome: AppInstallOutcome.invalidPackage,
          message: '安装包不存在，请重新下载',
        );
      }
      switch (operatingSystem) {
        case 'windows':
          await _launch(path, const []);
          return (outcome: AppInstallOutcome.launchedAndExit, message: null);
        case 'macos':
          await _launch('open', [path]);
        case 'linux':
          await _launch('xdg-open', [file.parent.path]);
        default:
          return failure;
      }
      return (outcome: AppInstallOutcome.openedExternal, message: null);
    } on Exception {
      return failure;
    }
  }

  // Core 将发行版本、构建号和摘要前 12 位写入缓存文件名。
  static final _package = RegExp(
    r'^UBAA-(\d+)\.(\d+)\.(\d+)-(\d+)-[0-9a-fA-F]{12}\.(apk|exe|dmg|tar\.gz)$',
  );
  static final _version = RegExp(r'^(\d+)\.(\d+)\.(\d+)(?:\+(\d+))?$');

  bool _installed(RegExpMatch file, RegExpMatch current) {
    for (var i = 1; i <= 4; i++) {
      final order = BigInt.parse(
        file[i]!,
      ).compareTo(BigInt.parse(current[i] ?? '0'));
      if (order != 0) return order < 0;
    }
    return true;
  }

  @override
  Future<void> cleanupStalePackages(
    String cacheDir,
    String currentVersion,
  ) async {
    final current = _version.firstMatch(currentVersion);
    final cutoff = DateTime.now().subtract(const Duration(days: 7));
    await for (final entry in Directory(cacheDir).list(followLinks: false)) {
      if (entry is! File) continue;
      final name = paths.basename(entry.path);
      final package = _package.firstMatch(name);
      try {
        if (name.endsWith('.part')
            ? (await entry.lastModified()).isBefore(cutoff)
            : current != null &&
                  package != null &&
                  _installed(package, current)) {
          await entry.delete();
        }
      } on FileSystemException {
        // 系统可能仍在使用安装包，下次启动再清理。
        continue;
      }
    }
  }
}
