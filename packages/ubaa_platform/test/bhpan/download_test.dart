import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_platform/ubaa_platform.dart';
import '../support/test_tmp.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('cn.edu.buaa.ubaa/agenda-file');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory root;
  setUp(() async {
    root = createTestTempDirectory('ubaa_platform_bhpan_download');
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    if (await root.exists()) await root.delete(recursive: true);
  });
  for (final os in ['android', 'ios', 'ohos']) {
    test('$os 只把本机文件路径交给原生通道并在交付后清理正文', () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        if (call.method == 'select') return 'selection';
        if (call.method == 'writeFile') {
          final args = Map<Object?, Object?>.from(call.arguments as Map);
          expect(args.containsKey('bytes'), false);
          expect(
            await File(args['path'] as String).readAsString(),
            'synthetic body',
          );
        }
        return null;
      });
      final folder = await root.createTemp('body_');
      final saver = SystemBhpanFileSaver(
        operatingSystem: os,
        stagingDirectory: () async => folder,
      );
      final destination = (await saver.select('report.txt', () => true))!;
      // Android 禁止普通应用建立硬链接；私有暂存文件须允许 Core 用重命名交付。
      expect(destination.overwrite, isTrue);
      expect(File(destination.path).parent.path, folder.path);
      expect(await File(destination.path).exists(), isFalse);
      await File(destination.path).writeAsString('synthetic body');
      await destination.deliver(() => true);
      await destination.discard();
      expect(calls.map((call) => call.method), ['select', 'writeFile']);
      expect((calls.first.arguments as Map)['kind'], 'binary');
      expect(await folder.exists(), false);
    });
  }
  test('选择取消与选择期间换号均不创建正文目录', () async {
    var current = true, created = 0, round = 0;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'select') {
        round++;
        if (round == 1) return null;
        current = false;
        return 'selection';
      }
      return null;
    });
    final saver = SystemBhpanFileSaver(
      operatingSystem: 'ios',
      stagingDirectory: () async {
        created++;
        return root.createTemp('body_');
      },
    );
    expect(await saver.select('report.txt', () => current), null);
    expect(await saver.select('report.txt', () => current), null);
    expect(created, 0);
    expect(calls, ['select', 'select', 'discard']);
  });
  test('交付前换号拒绝文件写入且原生丢弃失败仍清理本机正文', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'select') return 'selection';
      if (call.method == 'discard') throw PlatformException(code: 'closed');
      return null;
    });
    final folder = await root.createTemp('body_');
    final destination = (await SystemBhpanFileSaver(
      operatingSystem: 'ohos',
      stagingDirectory: () async => folder,
    ).select('report.txt', () => true))!;
    await File(destination.path).writeAsString('synthetic body');
    await expectLater(
      destination.deliver(() => false),
      throwsA(isA<UiError>()),
    );
    await expectLater(destination.discard(), throwsA(isA<PlatformException>()));
    expect(calls, ['select', 'discard']);
    expect(await folder.exists(), false);
  });
  for (final os in ['android', 'ohos']) {
    test('$os 文件选择只交付路径并只释放一次缓存副本', () async {
      final calls = <String>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call.method);
        if (call.method == 'releaseFile') {
          expect(call.arguments, {'path': '/cache/selected'});
        }
        if (call.method == 'pickFile') {
          return {'path': '/cache/selected', 'name': 'report.txt'};
        }
        return null;
      });
      final file = (await SystemBhpanFilePicker(operatingSystem: os).pick())!;
      expect(file.path, '/cache/selected');
      expect(file.name, 'report.txt');
      await file.release();
      await file.release();
      expect(calls, ['pickFile', 'releaseFile']);
    });
  }
  test('Android 取消选择不读取正文、不发释放请求', () async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    expect(
      await const SystemBhpanFilePicker(operatingSystem: 'android').pick(),
      isNull,
    );
    expect(calls, ['pickFile']);
  });
  test('原生交付拒绝后清理私有正文并保留不可用错误分类', () async {
    for (final code in [
      'exists',
      'cleanup_failed',
      'unsupported_destination',
      'write_failed',
    ]) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'select') return 'selection';
        if (call.method == 'writeFile') throw PlatformException(code: code);
        return null;
      });
      final folder = await root.createTemp('body_');
      final destination = (await SystemBhpanFileSaver(
        operatingSystem: 'ohos',
        stagingDirectory: () async => folder,
      ).select('report.txt', () => true))!;
      await File(destination.path).writeAsString('synthetic body');
      await expectLater(
        destination.deliver(() => true),
        throwsA(
          isA<UiError>().having(
            (error) => error.code,
            '错误分类',
            code == 'unsupported_destination'
                ? UbaaErrorCode.unsupported
                : UbaaErrorCode.invalidInput,
          ),
        ),
      );
      await destination.discard();
      expect(await folder.exists(), false);
    }
  });
}
