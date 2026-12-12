import 'dart:io';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:ubaa_bindings/ubaa_bindings.dart';

Future<void>? _rustSimInit;

/// 定位仓库根目录（兼容从仓库根或 `apps/ubaa_flutter` 运行测试）。
Directory locateRepoRoot() {
  var current = Directory.current.absolute;
  for (var i = 0; i < 6; i++) {
    final cargo = File('${current.path}/Cargo.toml');
    final fixtures = Directory('${current.path}/fixtures');
    if (cargo.existsSync() && fixtures.existsSync()) {
      return current;
    }
    final parent = current.parent;
    if (parent.path == current.path) break;
    current = parent;
  }
  throw StateError('无法从 ${Directory.current.path} 定位 UBAA2 仓库根目录');
}

/// 定位使用 `--features ux-sim` 编译出的真实 Rust Bridge 动态库。
File locateUxSimLibrary() {
  final root = locateRepoRoot();
  final fileName = switch (Platform.operatingSystem) {
    'macos' => 'libubaa_flutter_bridge.dylib',
    'linux' => 'libubaa_flutter_bridge.so',
    'windows' => 'ubaa_flutter_bridge.dll',
    final other => throw UnsupportedError('不支持的桌面测试平台：$other'),
  };
  final targetDir = Platform.environment['CARGO_TARGET_DIR'];
  final baseDir = (targetDir != null && targetDir.isNotEmpty)
      ? targetDir
      : '${root.path}/target';
  final library = File('$baseDir/debug/$fileName');
  if (!library.existsSync()) {
    throw StateError(
      '未找到回环仿真 Rust 动态库：${library.path}\n'
      '请先运行：cargo build --locked -p ubaa_flutter_bridge --features ux-sim',
    );
  }
  return library;
}

/// 初始化真实 FRB Rust 动态库（同进程仅执行一次）。
Future<void> initializeUxSimRustLibrary() => _rustSimInit ??= _initialize();

Future<void> _initialize() async {
  await RustLib.init(
    externalLibrary: ExternalLibrary.open(locateUxSimLibrary().path),
  );
  if (bridgeHello() != 'UBAA FRB 2.13.0 ux-sim') {
    throw StateError('动态库缺少 ux-sim 标识，已在发出请求前停止');
  }
}

/// 读取 `fixtures/` 下的脱敏夹具文本。
String readFixtureText(String relativePath) {
  final root = locateRepoRoot();
  final file = File('${root.path}/fixtures/$relativePath');
  if (!file.existsSync()) {
    throw StateError('缺少脱敏夹具：${file.path}');
  }
  return file.readAsStringSync();
}
