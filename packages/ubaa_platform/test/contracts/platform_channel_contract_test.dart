import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _android =
    'apps/ubaa_flutter/android/app/src/main/kotlin/cn/edu/ubaa/ubaa_flutter';
const _ios = 'apps/ubaa_flutter/ios/Runner';
const _macos = 'apps/ubaa_flutter/macos/Runner';
const _windows = 'apps/ubaa_flutter/windows/runner';
const _ohos = 'apps/ubaa_ohos/ohos/entry/src/main/ets/platform';

typedef _Host = ({String path, Set<String> methods, Set<String> callbacks});

// 自有通道按平台登记方法及回调。EventChannel 使用 Flutter 的 listen/cancel。
const _channels = <String, Map<String, _Host>>{
  'cn.edu.buaa.ubaa/agenda-file': {
    'Android': (
      path: '$_android/platform/AgendaFileChannel.kt',
      methods: {
        'shareReport',
        'pickFiles',
        'releaseFile',
        'renderScanPdf',
        'selectFolder',
        'writeFolderFile',
        'discardFolder',
        'select',
        'write',
        'writeFile',
        'discard',
      },
      callbacks: {},
    ),
    'iOS': (
      path: '$_ios/AgendaFilePlugin.swift',
      methods: {
        'shareReport',
        'selectFolder',
        'select',
        'writeFolderFile',
        'writeFile',
        'write',
        'discardFolder',
        'discard',
      },
      callbacks: {},
    ),
    'macOS': (
      path: '$_macos/MainFlutterWindow.swift',
      methods: {'shareReport'},
      callbacks: {},
    ),
    'Windows': (
      path: '$_windows/scan_pdf_channel.cpp',
      methods: {'renderScanPdf'},
      callbacks: {},
    ),
    'OHOS': (
      path: '$_ohos/AgendaFilePlugin.ets',
      methods: {
        'shareReport',
        'pickFolder',
        'pickFile',
        'pickFiles',
        'releaseFile',
        'select',
        'write',
        'resolveFile',
        'discard',
      },
      callbacks: {},
    ),
  },
  'cn.edu.buaa.ubaa/bhpan-preview': {
    'iOS': (
      path: '$_ios/BhpanPreviewPlugin.swift',
      methods: {'preview'},
      callbacks: {},
    ),
  },
  'cn.edu.buaa.ubaa/gallery-image': {
    'OHOS': (
      path: '$_ohos/GalleryImagePlugin.ets',
      methods: {'saveImage'},
      callbacks: {},
    ),
  },
  'cn.edu.buaa.ubaa/appearance': {
    'Android': (
      path: '$_android/platform/AppearanceChannel.kt',
      methods: {'setThemeMode'},
      callbacks: {},
    ),
  },
  'cn.edu.buaa.ubaa/private-paths': {
    'Android': (
      path: '$_android/platform/PrivatePaths.kt',
      methods: {'configDirectory'},
      callbacks: {},
    ),
  },
  'cn.edu.buaa.ubaa/schedule-widgets': {
    'Android': (
      path: '$_android/widgets/WidgetChannel.kt',
      methods: {'begin', 'publish'},
      callbacks: {},
    ),
    'iOS': (
      path: '$_ios/ScheduleWidgetPlugin.swift',
      methods: {'begin', 'publish'},
      callbacks: {},
    ),
  },
  'cn.edu.buaa.ubaa/widget-launch': {
    'Android': (
      path: '$_android/widgets/WidgetChannel.kt',
      methods: {'take'},
      callbacks: {'launch'},
    ),
    'iOS': (
      path: '$_ios/ScheduleWidgetPlugin.swift',
      methods: {'take'},
      callbacks: {'launch'},
    ),
  },
  'cn.edu.ubaa/default_network': {
    'Android': (
      path: '$_android/platform/DefaultNetworkChannel.kt',
      methods: {'current'},
      callbacks: {},
    ),
  },
  'cn.edu.ubaa/default_network/events': {
    'Android': (
      path: '$_android/platform/DefaultNetworkChannel.kt',
      methods: {'listen', 'cancel'},
      callbacks: {},
    ),
  },
  'cn.edu.ubaa/command': {
    'macOS': (
      path: '$_macos/CommandRunner.swift',
      methods: {
        'config',
        'configure',
        'complete',
        'stdout',
        'stderr',
        'readLine',
        'readBody',
      },
      callbacks: {'cancel', 'deadline'},
    ),
    'Windows': (
      path: '$_windows/command_main.cpp',
      methods: {
        'config',
        'configure',
        'complete',
        'stdout',
        'stderr',
        'readLine',
        'readBody',
      },
      callbacks: {'cancel', 'deadline'},
    ),
  },
};

final _methodComparison = RegExp(
  r'''\b(?:call\.method(?:_name\(\))?|method)\s*(?:===?|!==?)\s*(['"][A-Za-z][A-Za-z0-9]*['"])''',
);
final _quoted = RegExp(r'''['"]([A-Za-z][A-Za-z0-9]*)['"]''');
Set<String> _names(Iterable<String> pieces) => {
  for (final piece in pieces)
    for (final match in _quoted.allMatches(piece)) match[1]!,
};
Iterable<String> _captures(RegExp pattern, String source) =>
    pattern.allMatches(source).map((match) => match[1]!);

String _after(String source, String marker) {
  final index = source.indexOf(marker);
  expect(index, isNonNegative, reason: '缺少注册入口 $marker');
  return source.substring(index + marker.length);
}

String _before(String source, String marker) {
  final index = source.indexOf(marker);
  expect(index, isNonNegative, reason: '缺少注册入口 $marker');
  return source.substring(0, index);
}

Set<String> _nativeMethods(String id, String platform, String source) {
  if (id.endsWith('/events')) {
    expect(source, contains('events.setStreamHandler(this)'));
    return {
      for (final name in ['listen', 'cancel'])
        if (source.contains(
          'override fun on${name[0].toUpperCase()}${name.substring(1)}(',
        ))
          name,
    };
  }
  if (id.endsWith('/default_network')) {
    source = _before(
      _after(source, 'methods.setMethodCallHandler'),
      'events.setStreamHandler',
    );
  }
  if (id.endsWith('/widget-launch')) {
    const start = 'launchChannel.setMethodCallHandler';
    source = _before(
      _after(source, start),
      platform == 'Android'
          ? 'channel.setMethodCallHandler'
          : 'registrar.addMethodCallDelegate',
    );
  }
  if (id.endsWith('/schedule-widgets')) {
    source = _after(
      source,
      platform == 'Android'
          ? 'channel.setMethodCallHandler'
          : 'switch call.method',
    );
  }
  return _names([
    ..._captures(_methodComparison, source),
    if (platform == 'Android')
      ..._captures(
        RegExp(r'^\s*((?:"\w+"\s*,\s*)*"\w+")\s*->', multiLine: true),
        source.contains('when (call.method)')
            ? _before(
                _after(source, 'when (call.method)'),
                'else -> result.notImplemented()',
              )
            : '',
      ),
    if (platform == 'Android')
      ..._captures(RegExp(r'call\.method\s+!in\s+listOf\(([^)]*)\)'), source),
    if (platform == 'iOS')
      ..._captures(
        RegExp(r'^\s*case\s+((?:"\w+"\s*,\s*)*"\w+")\s*:', multiLine: true),
        source,
      ),
  ]);
}

Set<String> _nativeCallbacks(String id, String source) {
  if (!id.endsWith('/widget-launch') && !id.endsWith('/command')) return {};
  return _names(_captures(RegExp(r'\b[Ii]nvokeMethod\(([^,]*)'), source));
}

String _read(Directory root, String path) =>
    File.fromUri(root.uri.resolve(path)).readAsStringSync();

Directory _root() {
  var directory = Directory.current.absolute;
  while (!File.fromUri(
    directory.uri.resolve('rust-toolchain.toml'),
  ).existsSync()) {
    if (directory.parent.path == directory.path) fail('找不到仓库根目录');
    directory = directory.parent;
  }
  return directory;
}

Map<String, String> _dartSources(Directory root) => {
  for (final subtree in [
    'packages/ubaa_platform/lib',
    'apps/ubaa_flutter/lib',
    'apps/ubaa_ohos/lib',
  ])
    for (final file in Directory.fromUri(
      root.uri.resolve(subtree),
    ).listSync(recursive: true).whereType<File>())
      if (file.path.endsWith('.dart')) file.path: file.readAsStringSync(),
};

String _dartSource(String id, String path, String source) {
  if (path.endsWith('/bhpan_download.dart')) {
    const marker = 'class SystemBhpanFileSaver';
    return id.endsWith('/agenda-file')
        ? _after(source, marker)
        : _before(source, marker);
  }
  if (path.endsWith('/schedule_widgets.dart')) {
    const marker = 'class MethodChannelScheduleWidgetGateway';
    return id.endsWith('/schedule-widgets')
        ? _after(source, marker)
        : _before(source, marker);
  }
  return source;
}

void _expectMethods(Set<String> actual, Set<String> declared) {
  expect(
    actual,
    declared,
    reason:
        '缺少 ${declared.difference(actual)}，多出 ${actual.difference(declared)}',
  );
}

void main() {
  final root = _root();
  final dartSources = _dartSources(root);
  for (final MapEntry(key: id, value: hosts) in _channels.entries) {
    test('$id 的 Dart 调用与平台注册一致', () {
      final source = dartSources.entries
          .where((entry) => entry.value.contains("'$id'"))
          .map((entry) => _dartSource(id, entry.key, entry.value))
          .join('\n');
      expect(source, contains("'$id'"));
      final methods = id.endsWith('/events')
          ? {'listen', 'cancel'}
          : _names(
              _captures(
                RegExp(
                  r'''\binvoke(?:List|Map)?Method(?:<[^\n(]+>)?\(\s*('[A-Za-z][A-Za-z0-9]*')''',
                ),
                source,
              ),
            );
      expect(methods, {for (final host in hosts.values) ...host.methods});
      expect(_names(_captures(_methodComparison, source)), {
        for (final host in hosts.values) ...host.callbacks,
      });
    });
    for (final MapEntry(key: platform, value: host) in hosts.entries) {
      test('$platform 的 $id 处理全部已登记方法', () {
        final source = _read(root, host.path);
        expect(source, anyOf(contains('"$id"'), contains("'$id'")));
        _expectMethods(_nativeMethods(id, platform, source), host.methods);
        expect(_nativeCallbacks(id, source), host.callbacks);
      });
    }
  }

  test('新登记的方法缺少平台处理分支时集合有差异', () {
    const id = 'cn.edu.buaa.ubaa/bhpan-preview';
    final host = _channels[id]!['iOS']!;
    final declared = {...host.methods, 'syntheticNewMethod'};
    final native = _nativeMethods(id, 'iOS', _read(root, host.path));
    expect(
      () => _expectMethods(native, declared),
      throwsA(
        isA<TestFailure>().having(
          (failure) => failure.message,
          '缺少的方法',
          contains('syntheticNewMethod'),
        ),
      ),
    );
  });
}
