import 'dart:async';
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

Matcher _failure(PlatformQrScanFailure failure) =>
    isA<PlatformQrScanException>().having(
      (error) => error.failure,
      '错误',
      failure,
    );

void main() {
  test('内存扫码器返回设定结果并记录扫描次数', () async {
    final scanner = MemoryQrScanner(value: '示例二维码');
    expect(await scanner.scan(), '示例二维码');
    scanner.setValue(null);
    expect(await scanner.scan(), isNull);
    expect(scanner.scanCount, 2);
  });

  test('没有扫码能力时返回稳定错误', () async {
    await expectLater(
      const UnavailableQrScanner().scan(),
      throwsA(_failure(PlatformQrScanFailure.unavailable)),
    );
  });

  test('桌面取消选图静默返回且不解码', () async {
    final scanner = DesktopFileQrScanner(
      selectFile: () async => null,
      decode: (_) async => fail('取消时不解码'),
    );
    expect(await scanner.scan(), isNull);
  });

  test('桌面选图把文件字节交给解码回调，只返回二维码文本', () async {
    final bytes = Uint8List.fromList([1, 2, 3]);
    var decodeCount = 0;
    final scanner = DesktopFileQrScanner(
      selectFile: () async => XFile.fromData(bytes),
      decode: (input) async {
        expect(input, bytes);
        decodeCount++;
        return '示例二维码';
      },
    );
    expect(await scanner.scan(), '示例二维码');
    expect(decodeCount, 1);
  });

  test('读取声明超限或读取期间增长的图片时不调用解码', () async {
    for (final file in [_OversizeFile(), _GrowingFile()]) {
      final scanner = DesktopFileQrScanner(
        selectFile: () async => file,
        decode: (_) async => fail('超限时不解码'),
      );
      await expectLater(
        scanner.scan(),
        throwsA(_failure(PlatformQrScanFailure.imageTooLarge)),
      );
    }
  });

  test('大小恰好为 16 MiB 的图片可进入解码', () async {
    const length = 16 * 1024 * 1024;
    final scanner = DesktopFileQrScanner(
      selectFile: () async => XFile.fromData(Uint8List(length)),
      decode: (bytes) async {
        expect(bytes.length, length);
        return '示例二维码';
      },
    );
    expect(await scanner.scan(), '示例二维码');
  });

  test('选择器、文件及解码异常各自映射为稳定错误', () async {
    final scanner = DesktopFileQrScanner(
      selectFile: () async => throw StateError('系统异常正文'),
      decode: (_) async => fail('选择失败时不解码'),
    );
    await expectLater(
      scanner.scan(),
      throwsA(_failure(PlatformQrScanFailure.unavailable)),
    );
    final unreadable = DesktopFileQrScanner(
      selectFile: () async => _UnreadableFile(),
      decode: (_) async => fail('读取失败时不解码'),
    );
    await expectLater(
      unreadable.scan(),
      throwsA(_failure(PlatformQrScanFailure.unreadableImage)),
    );
    final invalid = DesktopFileQrScanner(
      selectFile: () async => XFile.fromData(Uint8List(1)),
      decode: (_) async => throw StateError('解码异常正文'),
    );
    await expectLater(
      invalid.scan(),
      throwsA(_failure(PlatformQrScanFailure.invalidQrImage)),
    );
  });
}

class _OversizeFile extends XFile {
  _OversizeFile() : super('/synthetic/image.png');

  @override
  Future<int> length() async => 16 * 1024 * 1024 + 1;

  @override
  Stream<Uint8List> openRead([int? start, int? end]) => fail('不得读取超限文件');
}

class _GrowingFile extends XFile {
  _GrowingFile() : super.fromData(Uint8List(16 * 1024 * 1024 + 1));

  @override
  Future<int> length() async => 1;
}

class _UnreadableFile extends _OversizeFile {
  @override
  Future<int> length() async => throw StateError('系统异常正文');
}
