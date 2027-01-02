import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ohos/main.dart';
import 'package:ubaa_ohos/ohos_video_playback.dart';
import 'package:ubaa_ohos/ohos_web_view.dart';
import 'package:ubaa_app/platform.dart';

void main() {
  test('OHOS 入口按固定顺序委托共享宿主', () async {
    final events = <String>[];
    final capabilities = PlatformCapabilities(
      accountStore: LocalAccountStore.ephemeral(),
      photoPicker: MemoryPhotoPicker(),
      permissionGateway: MemoryPermissionGateway(),
      locationProvider: const UnavailableLocationProvider(),
      videoPlayback: const OhosVideoPlaybackCapability(),
      webView: const OhosWebViewCapability(),
      galleryImageSaver: createDefaultGalleryImageSaver(
        operatingSystem: 'ohos',
      ),
    );
    Widget? launchedApp;

    await bootstrapUbaaOhosApp(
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
    final host = launchedApp! as UbaaOhosApp;
    expect(host.localAccountStore, same(capabilities.accountStore));
    expect(host.media.photoPicker, same(capabilities.photoPicker));
    expect(host.media.permissionGateway, same(capabilities.permissionGateway));
    expect(host.media.locationProvider, same(capabilities.locationProvider));
    expect(host.media.galleryImageSaver, same(capabilities.galleryImageSaver));
    expect(host.media.galleryImageSaver.isAvailable, isTrue);
    expect(host.media.videoPlayback, same(capabilities.videoPlayback));
    expect(host.media.videoPlayback, isA<OhosVideoPlaybackCapability>());
    expect(host.media.webView, same(capabilities.webView));
    expect(host.media.webView, isA<OhosWebViewCapability>());
  });
}
