import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_domain/ubaa_domain.dart';
import 'package:ubaa_platform/src/infrastructure/cloud_print_file.dart';

void main() {
  test('逐份保留原始数据，同名避让，拒绝离开所选目录', () async {
    final directory = await Directory.systemTemp.createTemp(
      'ubaa-cloud-print-test-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final folder = LocalPrintDownloadFolder(directory);
    final existing = File.fromUri(directory.uri.resolve('scan.pdf'));
    await existing.writeAsBytes([0]);

    expect(
      await folder.save('scan.pdf', Uint8List.fromList([1, 2, 3]), () => true),
      'scan (1).pdf',
    );
    expect(await existing.readAsBytes(), [0]);
    expect(
      await File.fromUri(directory.uri.resolve('scan%20(1).pdf')).readAsBytes(),
      [1, 2, 3],
    );
    expect(
      await folder.save('../notes.pdf', Uint8List.fromList([4]), () => true),
      '_notes.pdf',
    );
    await expectLater(
      folder.save('other.pdf', Uint8List(1), () => false),
      throwsA(isA<UiError>()),
    );
    expect(
      await File.fromUri(directory.uri.resolve('other.pdf')).exists(),
      isFalse,
    );
  });

  test(
    'OHOS 下载目录统一经原生 selectFolder、writeFolderFile 与 discardFolder 交付',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('cn.edu.buaa.ubaa/agenda-file');
      const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
      final stagingRoot = await Directory.systemTemp.createTemp(
        'ubaa-cloud-print-staging-',
      );
      final calls = <MethodCall>[];
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        pathProvider,
        (_) async => stagingRoot.path,
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'selectFolder' => 'ohos-sel-1',
          'writeFolderFile' => '扫描件 (1).pdf',
          'discardFolder' => null,
          _ => fail('未预期的方法 ${call.method}'),
        };
      });
      addTearDown(() async {
        messenger.setMockMethodCallHandler(channel, null);
        messenger.setMockMethodCallHandler(pathProvider, null);
        await stagingRoot.delete(recursive: true);
      });

      final folder = (await const SystemCloudPrintFiles(
        operatingSystem: 'ohos',
      ).pickFolder(() => true))!;
      final saved = await folder.save(
        '扫描件.pdf',
        Uint8List.fromList([1, 2, 3]),
        () => true,
      );
      expect(saved, '扫描件 (1).pdf');
      await folder.close();

      expect(calls.map((c) => c.method).toList(), [
        'selectFolder',
        'writeFolderFile',
        'discardFolder',
      ]);
      final writeArgs = Map<Object?, Object?>.from(calls[1].arguments as Map);
      expect(writeArgs['selection'], 'ohos-sel-1');
      expect(writeArgs['name'], '扫描件.pdf');
      expect(
        writeArgs['path'],
        isA<String>().having((s) => s.isNotEmpty, 'path', isTrue),
      );
      expect(calls[2].arguments, {'selection': 'ohos-sel-1'});
    },
  );
}
