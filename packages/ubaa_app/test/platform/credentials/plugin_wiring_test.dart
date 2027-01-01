import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('Android 首次算法初始化允许迁移并禁止静默重置', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const plugin = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final values = <String, String>{};
    messenger.setMockMethodCallHandler(plugin, (call) async {
      final args = call.arguments as Map<Object?, Object?>;
      final options = args['options']! as Map<Object?, Object?>;
      if (options['migrateOnAlgorithmChange'] != 'true' ||
          options['resetOnError'] != 'false') {
        throw PlatformException(code: 'storage_initialization_failed');
      }
      final key = args['key']! as String;
      switch (call.method) {
        case 'read':
          return values[key];
        case 'write':
          values[key] = args['value']! as String;
        case 'delete':
          values.remove(key);
      }
      return null;
    });
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      messenger.setMockMethodCallHandler(plugin, null);
    });
    final storage = SecureStorage(
      transport: const PlatformSecureStorageTransport(
        operatingSystem: 'android',
      ),
    );
    await storage.write('school_cred.demo', 'synthetic');
    expect(values.keys.single, 'ubaa.material.v3.school_cred.demo');
    await storage.delete('school_cred.demo');
    expect(values, isEmpty);
  });

  test('OHOS沿通用插件接口发送固定加密选项且禁止错误重置', () async {
    const plugin = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    const removed = MethodChannel('cn.edu.buaa.ubaa/secure-material');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <String>[];
    messenger.setMockMethodCallHandler(
      removed,
      (_) async => fail('不得调用已移除的宿主通道'),
    );
    messenger.setMockMethodCallHandler(plugin, (call) async {
      calls.add(call.method);
      final args = call.arguments as Map<Object?, Object?>;
      final options = args['options']! as Map<Object?, Object?>;
      expect(options['resetOnError'], 'false');
      expect(options['ohosStorageCipherAlgorithm'], 'AES_GCM_NoPadding');
      expect(
        options['ohosKeyCipherAlgorithm'],
        'RSA_ECB_OAEPwithSHA_256andMGF1Padding',
      );
      if (call.method == 'readAll') return {'fixture-key': 'fixture-value'};
      expect(args['key'], 'fixture-key');
      return call.method == 'read' ? 'fixture-value' : null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(plugin, null);
      messenger.setMockMethodCallHandler(removed, null);
    });
    const transport = PlatformSecureStorageTransport(operatingSystem: 'ohos');
    await transport.write('fixture-key', 'fixture-value');
    expect(await transport.read('fixture-key'), 'fixture-value');
    expect(await transport.readAll(), {'fixture-key': 'fixture-value'});
    await transport.delete('fixture-key');
    expect(calls, ['write', 'read', 'readAll', 'delete']);
  });
}
