import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

const _android =
    'apps/ubaa_flutter/android/app/src/main/kotlin/cn/edu/ubaa/ubaa_flutter';
const _ios = 'apps/ubaa_flutter/ios/Runner';
const _macos = 'apps/ubaa_flutter/macos/Runner';
const _windows = 'apps/ubaa_flutter/windows/runner';
const _ohos = 'apps/ubaa_ohos/ohos/entry/src/main/ets/platform';
const _ohosCards = 'apps/ubaa_ohos/ohos/entry/src/main/ets/homecard';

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
        'selectFolder',
        'writeFolderFile',
        'discardFolder',
        'pickFile',
        'pickFiles',
        'releaseFile',
        'select',
        'write',
        'writeFile',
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
    'OHOS': (
      path: '$_ohosCards/HomeCardPlugin.ets',
      methods: {'begin', 'publish'},
      callbacks: {},
    ),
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
    'OHOS': (
      path: '$_ohosCards/HomeCardPlugin.ets',
      methods: {'take'},
      callbacks: {'launch'},
    ),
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

String _handlerBody(String source, String registration, [String? handler]) {
  final registered = RegExp(registration).firstMatch(source);
  if (registered == null) fail('缺少通道注册入口 $registration');
  final bodySource = source.substring(registered.end);
  final bodyStart = handler == null
      ? 0
      : RegExp(handler).firstMatch(bodySource)?.end;
  if (bodyStart == null) fail('缺少已注册的处理器 $handler');
  final braces = RegExp(
    r'''(?:"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|//[^\n]*|/\*[\s\S]*?\*/)|[{}]''',
  );
  var depth = 1;
  for (final token in braces.allMatches(bodySource, bodyStart)) {
    if (token[0] == '{') depth++;
    if (token[0] == '}' && --depth == 0) {
      return bodySource.substring(bodyStart, token.start);
    }
  }
  fail('已注册的处理器缺少结束花括号');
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
  final name = id.split('/').last;
  if (platform == 'OHOS' && name == 'schedule-widgets') {
    expect(source, contains('await this.handle(call, result, generation)'));
    const registration = r'\bthis\.schedule\.setMethodCallHandler\(this\)';
    final entry = _ohosMethods(
      source,
      registration,
      r'\bonMethodCall\([^{]+\{',
    );
    final implemented = _ohosMethods(
      source,
      registration,
      r'\bprivate async handle\([^{]+\{',
    );
    expect(entry, implemented, reason: 'OHOS 发布通道入口与实现不一致');
    return implemented;
  }
  if (platform == 'OHOS' && name == 'widget-launch') {
    final registered = _after(
      source,
      'this.launch.setMethodCallHandler(new LaunchChannelHandler())',
    );
    return _ohosMethods(
      registered,
      r'\bclass LaunchChannelHandler implements MethodCallHandler\s*\{',
      r'\bonMethodCall\([^{]+\{',
    );
  }
  final (registration, handler) = switch ((platform, name)) {
    ('OHOS', _) => (
      r'\bthis\.channel\.setMethodCallHandler\(\s*this\s*\)',
      r'\bonMethodCall\([^{]+\{',
    ),
    ('iOS' || 'Android', 'widget-launch') => (
      r'\blaunchChannel\.setMethodCallHandler\s*\{',
      null,
    ),
    ('iOS', _) => (
      r'\bregistrar\.addMethodCallDelegate\s*\(',
      r'\bfunc\s+handle\([^{]+\{',
    ),
    ('Android', 'default_network') => (
      r'\bmethods\.setMethodCallHandler\s*\{',
      null,
    ),
    ('macOS', 'agenda-file') => (
      r'\breportChannel\?\.setMethodCallHandler\s*\{',
      null,
    ),
    ('Windows', _) => (
      r'\bchannel_?\.SetMethodCallHandler\(\s*\[[^\]]*\][^{]*\{',
      null,
    ),
    _ => (r'\bchannel\.setMethodCallHandler\s*\{', null),
  };
  source = _handlerBody(source, registration, handler);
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

Set<String> _ohosMethods(String source, String registration, String handler) =>
    _names(
      _captures(_methodComparison, _handlerBody(source, registration, handler)),
    );

Set<String> _nativeCallbacks(String id, String source) {
  if (!id.endsWith('/widget-launch') && !id.endsWith('/command')) return {};
  if (source.contains(
    'class LaunchChannelHandler implements MethodCallHandler',
  )) {
    return _names(
      _captures(RegExp(r'\bthis\.launch\?\.invokeMethod\(([^,]*)'), source),
    );
  }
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
      if (file.path.endsWith('.dart')) file.uri.path: file.readAsStringSync(),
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

Set<String> _dartMethods(String id, String source) {
  final receivers = _captures(
    RegExp(
      r'''\b(\w+)\s*=\s*(?:\w+\s*\?\?\s*)?(?:const\s+)?MethodChannel\(\s*['"]''' +
          RegExp.escape(id) +
          r'''['"]''',
    ),
    source,
  ).toSet();
  if (receivers.isEmpty) fail('缺少 Dart 通道声明 $id');
  final calls = RegExp(
    '\\b(?:${receivers.join('|')})\\s*\\.\\s*'
    r'''invoke(?:List|Map)?Method(?:<[^\n(]+>)?\(\s*(['"][A-Za-z][A-Za-z0-9]*['"]|\w+)''',
  );
  return {
    for (final argument in _captures(calls, source))
      _dartMethodName(source, argument),
  };
}

String _dartMethodName(String source, String argument) {
  final literal = _quoted.firstMatch(argument);
  if (literal != null) return literal[1]!;
  final names = _names(
    _captures(
      RegExp(
        '\\bconst\\s+(?:String\\s+)?$argument\\s*=\\s*'
        r'''(['"][A-Za-z][A-Za-z0-9]*['"])\s*;''',
      ),
      source,
    ),
  );
  if (names.length != 1) fail('无法确定 Dart 通道方法 $argument');
  return names.single;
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
          .toList();
      expect(source, isNotEmpty);
      final methods = id.endsWith('/events')
          ? {'listen', 'cancel'}
          : {for (final file in source) ..._dartMethods(id, file)};
      expect(methods, {for (final host in hosts.values) ...host.methods});
      expect(_names(_captures(_methodComparison, source.join('\n'))), {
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

  test('常量传入的新通道方法仍需登记', () {
    const id = 'cn.edu.buaa.ubaa/bhpan-preview';
    final entry = dartSources.entries.singleWhere(
      (entry) => entry.value.contains("'$id'"),
    );
    final source = _dartSource(id, entry.key, entry.value).replaceFirst(
      'await SystemBhpanFilePreviewer.channel.invokeMethod<void>',
      "const method = 'preparePreview';\n"
          '      await SystemBhpanFilePreviewer.channel.invokeMethod<void>(method);\n'
          '      await SystemBhpanFilePreviewer.channel.invokeMethod<void>',
    );
    expect(_dartMethods(id, source), {'preview', 'preparePreview'});
  });

  test('OHOS 留有方法分支但移除注册时通道检查失败', () {
    const id = 'cn.edu.buaa.ubaa/gallery-image';
    final host = _channels[id]!['OHOS']!;
    final source = _read(
      root,
      host.path,
    ).replaceFirst('this.channel.setMethodCallHandler(this);', '');
    expect(
      () => _expectMethods(_nativeMethods(id, 'OHOS', source), host.methods),
      throwsA(isA<TestFailure>()),
    );
  });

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

  test('OHOS 卡片的两条通道必须分别注册', () {
    for (final entry in {
      'schedule-widgets': 'this.schedule.setMethodCallHandler(this);',
      'widget-launch':
          'this.launch.setMethodCallHandler(new LaunchChannelHandler());',
    }.entries) {
      final id = 'cn.edu.buaa.ubaa/${entry.key}';
      final host = _channels[id]!['OHOS']!;
      final source = _read(root, host.path).replaceFirst(entry.value, '');
      expect(
        () => _nativeMethods(id, 'OHOS', source),
        throwsA(isA<TestFailure>()),
      );
    }
  });

  test('OHOS 启动回调不能发送给发布通道', () {
    const id = 'cn.edu.buaa.ubaa/widget-launch';
    final source = _read(root, _channels[id]!['OHOS']!.path).replaceFirst(
      "this.launch?.invokeMethod('launch', link)",
      "this.schedule?.invokeMethod('launch', link)",
    );
    expect(_nativeCallbacks(id, source), isEmpty);
  });

  test('OHOS 真实发布入口与实现必须允许相同方法', () {
    const id = 'cn.edu.buaa.ubaa/schedule-widgets';
    final source = _read(root, _channels[id]!['OHOS']!.path);
    for (final changed in [
      source.replaceFirst(
        "call.method !== 'publish'",
        "call.method !== 'other'",
      ),
      source.replaceFirst(
        "call.method !== 'begin' && call.method !== 'publish'",
        "call.method !== 'begin' && call.method !== 'publish' && call.method !== 'other'",
      ),
    ]) {
      expect(
        () => _nativeMethods(id, 'OHOS', changed),
        throwsA(isA<TestFailure>()),
      );
    }
  });
}
