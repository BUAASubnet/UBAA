import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory coordination;
  setUp(() async {
    coordination = await Directory.systemTemp.createTemp(
      'ubaa_synthetic_factory_',
    );
  });
  tearDown(() async {
    await coordination.delete(recursive: true);
  });

  test('最小工厂隔离图片与位置初始化，GUI沿用同一账号和缓存密钥', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    const materials = MethodChannel(
      'plugins.it_nomads.com/flutter_secure_storage',
    );
    const photos = MethodChannel('plugins.flutter.io/image_picker');
    const permissions = MethodChannel(
      'flutter.baseflow.com/permissions/methods',
    );
    const location = MethodChannel('flutter.baseflow.com/geolocator');
    final values = <String, String>{};
    var photoCalls = 0, locationCalls = 0;
    messenger.setMockMethodCallHandler(
      paths,
      (_) async => '/synthetic/app-support',
    );
    messenger.setMockMethodCallHandler(materials, (call) async {
      final args = call.arguments as Map<Object?, Object?>;
      if (call.method == 'readAll') return values;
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
    messenger.setMockMethodCallHandler(photos, (call) async {
      expect(call.method, 'retrieve');
      photoCalls++;
      return null;
    });
    for (final channel in [permissions, location]) {
      messenger.setMockMethodCallHandler(channel, (_) async {
        locationCalls++;
        fail('初始化不得申请定位或权限');
      });
    }
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      for (final channel in [paths, materials, photos, permissions, location]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    final minimal = await createDefaultSessionPlatformCapabilities(
      preferences: MemoryPreferenceValues(),
      configDirectory: coordination.path,
      transport: const PlatformSecureStorageTransport(operatingSystem: 'ios'),
    );
    expect(photoCalls, 0);
    expect(locationCalls, 0);
    final accounts = minimal.accountStore;
    final before = await accounts.activate('synthetic-user', 'synthetic-only');
    final key = await accounts.accountKey(before.id);
    final gui = await createDefaultPlatformCapabilities(
      sessionCapabilities: minimal,
    );
    expect(photoCalls, 1);
    expect(locationCalls, 0);
    expect(gui.locationProvider.isAvailable, isFalse);
    expect(gui.accountStore, same(accounts));
    expect(await gui.accountStore.schoolPassword(before.id), 'synthetic-only');
    final again = await gui.accountStore.activate(before.username, 'new');
    expect(again.id, before.id);
    expect(await accounts.accountKey(again.id), key);
  });
}
