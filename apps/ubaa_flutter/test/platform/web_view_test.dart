import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_app/platform.dart';
import 'package:ubaa_flutter/flutter_web_view.dart';
import 'package:webview_flutter/webview_flutter.dart';

void main() {
  test('仅 Android / iOS / macOS 启用内嵌 WebView，其余平台降级为不可用', () {
    for (final os in ['android', 'ios', 'macos']) {
      final capability = createFlutterWebViewCapability(operatingSystem: os);
      expect(capability, isA<FlutterWebViewCapability>());
      expect(capability.isAvailable, isTrue);
    }
    for (final os in ['windows', 'linux', 'fuchsia']) {
      final capability = createFlutterWebViewCapability(operatingSystem: os);
      expect(capability, isA<UnavailableWebViewCapability>());
      expect(capability.isAvailable, isFalse);
      expect(
        () => capability.createController(
          initialUrl: Uri.https('mail.buaa.edu.cn'),
        ),
        throwsUnsupportedError,
      );
    }
  });

  test('UnavailableWebViewCapability.clearAllData 为安全空操作', () async {
    await const UnavailableWebViewCapability().clearAllData();
  });

  test('控制器开启 JS、绑定回调、代理操作并在 dispose 后拦截回调与请求', () async {
    final fakeController = _FakeWebViewController();
    _FakeNavigationDelegate? capturedDelegate;
    final events = <String>[];

    final capability = FlutterWebViewCapability(
      createWebViewController: () => fakeController,
      createNavigationDelegate:
          ({
            onPageStarted,
            onPageFinished,
            onProgress,
            onWebResourceError,
            onUrlChange,
          }) => capturedDelegate = _FakeNavigationDelegate(
            onPageStarted: onPageStarted,
            onPageFinished: onPageFinished,
            onProgress: onProgress,
            onWebResourceError: onWebResourceError,
            onUrlChange: onUrlChange,
          ),
      buildWebViewWidget: (controller, {key}) =>
          SizedBox(key: key, width: 10, height: 10),
    );

    final initialUrl = Uri.https('mail.buaa.edu.cn', '/');
    final controller = capability.createController(
      initialUrl: initialUrl,
      onPageStarted: (url) => events.add('start:$url'),
      onPageFinished: (url) => events.add('finish:$url'),
      onUrlChanged: (url) => events.add('url:$url'),
      onProgress: (p) => events.add('progress:$p'),
      onWebResourceError: (err) => events.add('err:$err'),
    );
    await pumpEventQueue();

    expect(fakeController.javaScriptMode, JavaScriptMode.unrestricted);
    expect(fakeController.userAgents, isEmpty);
    expect(fakeController.loadedUris, [initialUrl]);
    expect(capturedDelegate, isNotNull);

    capturedDelegate!.onPageStarted?.call('https://mail.buaa.edu.cn/');
    capturedDelegate!.onProgress?.call(50);
    capturedDelegate!.onUrlChange?.call(const UrlChange(url: null));
    capturedDelegate!.onUrlChange?.call(
      const UrlChange(url: 'https://mail.buaa.edu.cn/coremail/XT/index.jsp'),
    );
    capturedDelegate!.onWebResourceError?.call(
      const WebResourceError(
        errorCode: -1,
        description: 'subresource',
        isForMainFrame: false,
      ),
    );
    capturedDelegate!.onWebResourceError?.call(
      const WebResourceError(
        errorCode: -2,
        description: 'main-frame-error',
        isForMainFrame: true,
      ),
    );
    capturedDelegate!.onPageFinished?.call(
      'https://mail.buaa.edu.cn/coremail/XT/index.jsp',
    );

    expect(events, [
      'start:https://mail.buaa.edu.cn/',
      'progress:50',
      'url:https://mail.buaa.edu.cn/coremail/XT/index.jsp',
      'err:main-frame-error',
      'finish:https://mail.buaa.edu.cn/coremail/XT/index.jsp',
    ]);

    expect(controller.buildView(key: const ValueKey('wv')), isA<SizedBox>());
    expect(await controller.currentUrl(), 'https://mail.buaa.edu.cn/');
    expect(await controller.runJavaScriptReturningResult('1+1'), '2');
    await controller.runJavaScript('void 0');
    await controller.loadRequest(Uri.https('mail.buaa.edu.cn', '/next'));
    await controller.clearCache();
    await controller.clearLocalStorage();
    expect(fakeController.executedScripts, ['void 0']);
    expect(fakeController.cacheCleared, 1);
    expect(fakeController.localStorageCleared, 1);

    await controller.dispose();
    capturedDelegate!.onPageStarted?.call('https://ignored.invalid/');
    capturedDelegate!.onPageFinished?.call('https://ignored.invalid/');
    capturedDelegate!.onUrlChange?.call(
      const UrlChange(url: 'https://ignored.invalid/'),
    );
    capturedDelegate!.onProgress?.call(100);
    capturedDelegate!.onWebResourceError?.call(
      const WebResourceError(
        errorCode: -3,
        description: 'ignored',
        isForMainFrame: true,
      ),
    );
    expect(events, hasLength(5));
    expect(await controller.currentUrl(), isNull);
    expect(await controller.runJavaScriptReturningResult('1+1'), isNull);
  });

  test('传入 userAgent 时先调用 setUserAgent 再调用 loadRequest，未传时不调用', () async {
    final withUaController = _FakeWebViewController();
    final capabilityWithUa = FlutterWebViewCapability(
      createWebViewController: () => withUaController,
      createNavigationDelegate: ({
        onPageStarted,
        onPageFinished,
        onProgress,
        onWebResourceError,
        onUrlChange,
      }) => _FakeNavigationDelegate(),
    );

    const desktopUa = 'Desktop-Test-UA/1.0';
    final url = Uri.https('mail.buaa.edu.cn', '/');
    capabilityWithUa.createController(initialUrl: url, userAgent: desktopUa);
    await pumpEventQueue();

    expect(withUaController.userAgents, [desktopUa]);
    expect(withUaController.initSequence, [
      'setJavaScriptMode',
      'setNavigationDelegate',
      'setUserAgent:$desktopUa',
      'loadRequest:$url',
    ]);

    final withoutUaController = _FakeWebViewController();
    final capabilityWithoutUa = FlutterWebViewCapability(
      createWebViewController: () => withoutUaController,
      createNavigationDelegate: ({
        onPageStarted,
        onPageFinished,
        onProgress,
        onWebResourceError,
        onUrlChange,
      }) => _FakeNavigationDelegate(),
    );
    capabilityWithoutUa.createController(initialUrl: url);
    await pumpEventQueue();

    expect(withoutUaController.userAgents, isEmpty);
    expect(withoutUaController.initSequence, [
      'setJavaScriptMode',
      'setNavigationDelegate',
      'loadRequest:$url',
    ]);
  });

  test('clearAllData 清理 Cookie、缓存与本地存储，单项失败不阻塞后续清理', () async {
    final fakeController = _FakeWebViewController();
    final fakeCookies = _FakeCookieManager(fail: true);
    final capability = FlutterWebViewCapability(
      createWebViewController: () => fakeController,
      createCookieManager: () => fakeCookies,
    );

    await expectLater(capability.clearAllData(), throwsStateError);
    expect(fakeCookies.cleared, 1);
    expect(fakeController.cacheCleared, 1);
    expect(fakeController.localStorageCleared, 1);
  });
}

final class _FakeWebViewController extends Fake implements WebViewController {
  JavaScriptMode? javaScriptMode;
  final List<String?> userAgents = [];
  final List<String> initSequence = [];
  final List<Uri> loadedUris = [];
  final List<String> executedScripts = [];
  int cacheCleared = 0;
  int localStorageCleared = 0;

  @override
  Future<void> setJavaScriptMode(JavaScriptMode mode) async {
    javaScriptMode = mode;
    initSequence.add('setJavaScriptMode');
  }

  @override
  Future<void> setNavigationDelegate(NavigationDelegate delegate) async {
    initSequence.add('setNavigationDelegate');
  }

  @override
  Future<void> setUserAgent(String? userAgent) async {
    userAgents.add(userAgent);
    initSequence.add('setUserAgent:$userAgent');
  }

  @override
  Future<void> loadRequest(
    Uri uri, {
    LoadRequestMethod method = LoadRequestMethod.get,
    Map<String, String> headers = const <String, String>{},
    Uint8List? body,
  }) async {
    loadedUris.add(uri);
    initSequence.add('loadRequest:$uri');
  }

  @override
  Future<String?> currentUrl() async => 'https://mail.buaa.edu.cn/';

  @override
  Future<Object> runJavaScriptReturningResult(String javaScript) async => '2';

  @override
  Future<void> runJavaScript(String javaScript) async {
    executedScripts.add(javaScript);
  }

  @override
  Future<void> clearCache() async {
    cacheCleared++;
  }

  @override
  Future<void> clearLocalStorage() async {
    localStorageCleared++;
  }
}

final class _FakeCookieManager extends Fake implements WebViewCookieManager {
  _FakeCookieManager({this.fail = false});

  final bool fail;
  int cleared = 0;

  @override
  Future<bool> clearCookies() async {
    cleared++;
    if (fail) throw StateError('cookie error');
    return true;
  }
}

final class _FakeNavigationDelegate extends Fake implements NavigationDelegate {
  _FakeNavigationDelegate({
    this.onPageStarted,
    this.onPageFinished,
    this.onProgress,
    this.onWebResourceError,
    this.onUrlChange,
  });

  @override
  final PageEventCallback? onPageStarted;
  @override
  final PageEventCallback? onPageFinished;
  @override
  final ProgressCallback? onProgress;
  @override
  final WebResourceErrorCallback? onWebResourceError;
  final void Function(UrlChange change)? onUrlChange;
}
