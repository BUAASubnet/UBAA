import 'package:ubaa_test_support/memory_stores.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_flutter/flutter_web_view.dart';
import 'package:ubaa_flutter/main.dart';
import 'package:ubaa_flutter/media_kit_playback.dart';
import 'package:ubaa_app/platform.dart';

void main() {
  test('官方 Flutter 入口按固定顺序委托共享宿主', () async {
    final events = <String>[];
    final capabilities = PlatformCapabilities(
      accountStore: MemoryLocalAccountStore(),
      photoPicker: MemoryPhotoPicker(),
      permissionGateway: MemoryPermissionGateway(),
      locationProvider: const UnavailableLocationProvider(),
      videoPlayback: createMediaKitVideoPlaybackCapability(initialize: () {}),
      webView: createFlutterWebViewCapability(operatingSystem: 'macos'),
    );
    Widget? launchedApp;

    await bootstrapUbaaFlutterApp(
      ensureInitialized: () {
        events.add('ensureInitialized');
      },
      initializeRust: () async {
        events.add('RustLib.init');
      },
      debugHello: () {
        events.add('bridgeHello');
        return 'UBAA FRB 2.13.0';
      },
      createCapabilities: () async {
        events.add('createCapabilities');
        return capabilities;
      },
      runApplication: (app) {
        events.add('runApp');
        launchedApp = app;
      },
    );

    expect(events, <String>[
      'ensureInitialized',
      'runApp',
      'RustLib.init',
      'bridgeHello',
      'createCapabilities',
      'runApp',
    ]);
    final host = launchedApp! as UbaaFlutterApp;
    expect(host.localAccountStore, same(capabilities.accountStore));
    expect(host.media.photoPicker, same(capabilities.photoPicker));
    expect(host.media.permissionGateway, same(capabilities.permissionGateway));
    expect(host.media.locationProvider, same(capabilities.locationProvider));
    expect(host.media.videoPlayback, same(capabilities.videoPlayback));
    expect(host.media.videoPlayback, isA<MediaKitVideoPlaybackCapability>());
    expect(host.media.webView, same(capabilities.webView));
    expect(host.media.webView, isA<FlutterWebViewCapability>());
  });

  test('安全存储不可用时宿主仅使用内存', () async {
    final caps = await createDefaultSessionPlatformCapabilities(
      transport: _UnavailableTransport(),
      preferences: MemoryPreferenceValues(),
    );
    final capabilities = PlatformCapabilities(
      accountStore: caps.accountStore,
      photoPicker: MemoryPhotoPicker(),
      permissionGateway: MemoryPermissionGateway(),
      locationProvider: const UnavailableLocationProvider(),
    );
    Widget? launchedApp;

    await bootstrapUbaaFlutterApp(
      ensureInitialized: () {},
      initializeRust: () async {},
      debugHello: () => 'UBAA FRB 2.13.0',
      createCapabilities: () async => capabilities,
      runApplication: (app) => launchedApp = app,
    );

    expect(
      (launchedApp! as UbaaFlutterApp).localAccountStore!.ephemeral,
      isTrue,
    );
  });
}

final class _UnavailableTransport implements SecureStorageTransport {
  @override
  Future<Map<String, String>> readAll() async => _fail();
  Never _fail() => throw const SecureMaterialException();

  @override
  Future<String?> read(String key) async => _fail();

  @override
  Future<void> write(String key, String value) async => _fail();

  @override
  Future<void> delete(String key) async => _fail();
}
