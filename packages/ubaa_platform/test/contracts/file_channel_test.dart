import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/src/infrastructure/cloud_print_file.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

import '../support/test_tmp.dart';

const _agendaFile = MethodChannel('cn.edu.buaa.ubaa/agenda-file');
const _pathProvider = MethodChannel('plugins.flutter.io/path_provider');
bool _current() => true;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  setUp(() {
    root = createTestTempDirectory('ubaa_platform_file_channel');
    messenger.setMockMethodCallHandler(_pathProvider, (_) async => root.path);
  });
  tearDown(() async {
    for (final channel in [
      _agendaFile,
      _pathProvider,
      SystemBhpanFilePreviewer.channel,
    ]) {
      messenger.setMockMethodCallHandler(channel, null);
    }
    await root.delete(recursive: true);
  });

  final unsupported = isA<UiError>().having(
    (error) => error.code,
    '错误类别',
    UbaaErrorCode.unsupported,
  );
  final agendaUnavailable = throwsA(
    unsupported.having((error) => error.message, '提示', '此功能暂不支持'),
  );

  for (final unavailable in [true, false]) {
    test(
      'Quick Look ${unavailable ? '返回 unavailable' : '缺少处理器'}时预览功能不可用',
      () async {
        final previewer = SystemBhpanFilePreviewer(
          operatingSystem: 'ios',
          stagingDirectory: () => root.createTemp('preview'),
        );
        final destination = (await previewer.select('合成.pdf', _current))!;
        try {
          if (unavailable) {
            messenger.setMockMethodCallHandler(
              SystemBhpanFilePreviewer.channel,
              (_) async => throw PlatformException(code: 'unavailable'),
            );
          }
          await expectLater(
            destination.deliver(_current),
            throwsA(unsupported),
          );
        } finally {
          await destination.discard();
        }
      },
    );
  }

  for (final method in [
    'select',
    'write',
    'discard',
    'writeFile',
    'resolveFile',
    'shareReport',
    'pickFile',
    'releaseFile',
    'pickFiles',
    'pickFolder',
    'selectFolder',
    'writeFolderFile',
    'discardFolder',
    'renderScanPdf',
  ]) {
    test('agenda-file 的 $method 缺少处理器时报同一类别', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(_agendaFile, (call) async {
        calls.add(call.method);
        if (call.method == method) throw MissingPluginException();
        return _reply(call.method);
      });
      await expectLater(_useFileMethod(method, root), agendaUnavailable);
      expect(calls, contains(method));
    });
  }
}

Object _reply(String method) => switch (method) {
  'select' || 'selectFolder' => 'synthetic-selection',
  'pickFile' => {'path': '/synthetic/file', 'name': '合成.pdf'},
  _ => fail('收到未预期的方法 $method'),
};

Future<void> _useFileMethod(String method, Directory root) async {
  switch (method) {
    case 'select' || 'write' || 'discard':
      var scopeChecks = 0;
      await const SystemAgendaFileSaver(
        operatingSystem: 'ios',
      ).save('合成日历', '合成.ics', () => method != 'discard' || scopeChecks++ == 0);
    case 'writeFile' || 'resolveFile':
      final saver = SystemBhpanFileSaver(
        operatingSystem: method == 'resolveFile' ? 'ohos' : 'ios',
        stagingDirectory: () => root.createTemp('download'),
      );
      final destination = (await saver.select('合成.pdf', _current))!;
      try {
        await destination.deliver(_current);
      } finally {
        await destination.discard();
      }
    case 'shareReport':
      await const DiagnosticReportExporter(operatingSystem: 'ios').export('{}');
    case 'pickFile' || 'releaseFile':
      final file = (await const SystemBhpanFilePicker(
        operatingSystem: 'ohos',
      ).pick())!;
      await file.release();
    case 'pickFiles':
      await const SystemCloudPrintFiles(operatingSystem: 'android').pick();
    case 'pickFolder' || 'selectFolder':
      await SystemCloudPrintFiles(
        operatingSystem: method == 'pickFolder' ? 'ohos' : 'ios',
      ).pickFolder(_current);
    case 'writeFolderFile' || 'discardFolder':
      final folder = (await const SystemCloudPrintFiles(
        operatingSystem: 'ios',
      ).pickFolder(_current))!;
      if (method == 'writeFolderFile') {
        await folder.save('合成.pdf', Uint8List(1), _current);
      } else {
        await folder.close();
      }
    case 'renderScanPdf':
      await const SystemCloudPrintFiles(
        operatingSystem: 'android',
      ).renderPdf(Uint8List(1), 0, _current);
    default:
      fail('未执行文件方法 $method');
  }
}
