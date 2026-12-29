import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as paths;
import 'package:ubaa_app/platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('cn.edu.buaa.ubaa/private-paths');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('Android 空环境从原生私有目录启动，不依赖 HOME', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'configDirectory');
      return '/data/user/0/synthetic.app/no_backup/UBAA';
    });
    final directory = PrivateConfigDirectory(
      environment: {},
      operatingSystem: 'android',
    );
    await directory.initialize();
    expect(directory.resolve(), '/data/user/0/synthetic.app/no_backup/UBAA');
  });

  test('Windows 平台直接使用插件支持目录下的 UBAA 子目录', () async {
    final root = await Directory.systemTemp.createTemp('ubaa-win-dir-');
    addTearDown(() => root.delete(recursive: true));
    final support = Directory('${root.path}/cn.edu.ubaa/UBAA');
    final directory = PrivateConfigDirectory(
      environment: {},
      operatingSystem: 'windows',
      supportDirectory: () async => support,
    );
    await directory.initialize();
    expect(directory.resolve(), '${support.path}${Platform.pathSeparator}UBAA');
  });

  test('macOS 在当前目录不存在且旧 Containers 目录存在时沿用旧目录，否则使用当前目录', () async {
    final home = await Directory.systemTemp.createTemp('ubaa-macos-home-');
    addTearDown(() => home.delete(recursive: true));
    final support = Directory(
      '${home.path}/Library/Application Support/cn.edu.ubaa',
    );
    final current = Directory('${support.path}/UBAA');
    final legacy = Directory(
      '${home.path}/Library/Containers/cn.edu.ubaa/Data/Library/Application Support/cn.edu.ubaa/UBAA',
    );

    final fresh = PrivateConfigDirectory(
      environment: {},
      operatingSystem: 'macos',
      supportDirectory: () async => support,
    );
    await fresh.initialize();
    expect(paths.normalize(fresh.resolve()), paths.normalize(current.path));

    await legacy.create(recursive: true);
    final migrated = PrivateConfigDirectory(
      environment: {},
      operatingSystem: 'macos',
      supportDirectory: () async => support,
    );
    await migrated.initialize();
    expect(paths.normalize(migrated.resolve()), paths.normalize(legacy.path));

    await current.create(recursive: true);
    final preferred = PrivateConfigDirectory(
      environment: {},
      operatingSystem: 'macos',
      supportDirectory: () async => support,
    );
    await preferred.initialize();
    expect(paths.normalize(preferred.resolve()), paths.normalize(current.path));
  });

  test('Linux 在当前目录不存在且旧 ubaa_flutter 目录存在时沿用旧目录，否则使用当前目录', () async {
    final xdgData = await Directory.systemTemp.createTemp('ubaa-linux-data-');
    addTearDown(() => xdgData.delete(recursive: true));
    final support = Directory('${xdgData.path}/cn.edu.ubaa');
    final current = Directory('${support.path}/UBAA');
    final legacy = Directory('${xdgData.path}/ubaa_flutter/UBAA');

    final fresh = PrivateConfigDirectory(
      environment: {},
      operatingSystem: 'linux',
      supportDirectory: () async => support,
    );
    await fresh.initialize();
    expect(paths.normalize(fresh.resolve()), paths.normalize(current.path));

    await legacy.create(recursive: true);
    final migrated = PrivateConfigDirectory(
      environment: {},
      operatingSystem: 'linux',
      supportDirectory: () async => support,
    );
    await migrated.initialize();
    expect(paths.normalize(migrated.resolve()), paths.normalize(legacy.path));

    await current.create(recursive: true);
    final preferred = PrivateConfigDirectory(
      environment: {},
      operatingSystem: 'linux',
      supportDirectory: () async => support,
    );
    await preferred.initialize();
    expect(paths.normalize(preferred.resolve()), paths.normalize(current.path));

    // 即使 path_provider_linux 因旧 ~/.local/share/UBAA 存在而回退到 BINARY_NAME，仍定位到 cn.edu.ubaa/UBAA。
    final fallbackBinaryDir = PrivateConfigDirectory(
      environment: {},
      operatingSystem: 'linux',
      supportDirectory: () async => Directory('${xdgData.path}/UBAA'),
    );
    await fallbackBinaryDir.initialize();
    expect(
      paths.normalize(fallbackBinaryDir.resolve()),
      paths.normalize(current.path),
    );
  });

  test('未知平台拒绝启动，不回退公共目录', () async {
    final directory = PrivateConfigDirectory(
      environment: {},
      operatingSystem: 'fuchsia',
      supportDirectory: () async => Directory('/synthetic/app-support'),
    );
    await expectLater(
      directory.initialize(),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('iOS 和 OHOS 目录由插件取得，重复初始化只读取一次', () async {
    for (final os in ['ios', 'ohos']) {
      var calls = 0;
      final directory = PrivateConfigDirectory(
        environment: {},
        operatingSystem: os,
        supportDirectory: () async {
          calls++;
          return Directory('/synthetic/app-support');
        },
      );
      await directory.initialize();
      await directory.initialize();
      expect(
        paths.normalize(directory.resolve()),
        paths.normalize('/synthetic/app-support/UBAA'),
      );
      expect(calls, 1);
    }
  });
  test('插件失败或相对目录不退回公共目录', () async {
    for (final fail in [false, true]) {
      final directory = PrivateConfigDirectory(
        environment: {},
        operatingSystem: 'ios',
        supportDirectory: () async {
          if (fail) throw StateError('合成失败');
          return Directory('relative');
        },
      );
      await expectLater(
        directory.initialize(),
        throwsA(isA<FileSystemException>()),
      );
      expect(directory.resolve, throwsA(isA<FileSystemException>()));
    }
  });

  test('显式绝对目录优先，且相对配置不能被原生成功掩盖', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      return '/private/fixture-container/UBAA';
    });
    final configured = PrivateConfigDirectory(
      environment: {'UBAA_CONFIG_DIR': '/private/fixture-run'},
      operatingSystem: 'ios',
    );
    await configured.initialize();
    expect(configured.resolve(), '/private/fixture-run');
    final invalid = PrivateConfigDirectory(
      environment: {'UBAA_CONFIG_DIR': 'relative'},
      operatingSystem: 'ios',
    );
    await expectLater(
      invalid.initialize(),
      throwsA(isA<FileSystemException>()),
    );
    expect(calls, 0);
  });
}
