import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ohos/ohos_qr_scanner.dart';
import 'package:ubaa_platform/ubaa_platform.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('cn.edu.buaa.ubaa/qr-scan');
  final messenger = binding.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('系统扫码返回原文，用户取消返回空值', () async {
    for (final value in ['示例二维码', null]) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'scan');
        expect(call.arguments, isNull);
        return value;
      });
      expect(await const OhosQrScanner().scan(), value);
    }
  });

  test('插件缺失、系统失败或返回错误类型时报告稳定错误', () async {
    final unavailable = isA<PlatformQrScanException>().having(
      (error) => error.failure,
      '错误',
      PlatformQrScanFailure.unavailable,
    );
    await expectLater(const OhosQrScanner().scan(), throwsA(unavailable));
    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'unavailable', message: '系统异常正文');
    });
    await expectLater(const OhosQrScanner().scan(), throwsA(unavailable));
    messenger.setMockMethodCallHandler(channel, (_) async => 1);
    await expectLater(const OhosQrScanner().scan(), throwsA(unavailable));
  });
}
