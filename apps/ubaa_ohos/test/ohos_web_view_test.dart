import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ubaa_ohos/ohos_web_view.dart';
import 'package:webview_flutter/webview_flutter.dart';

void main() {
  test('OhosWebViewCapability 启用 JS、转发导航回调并在 dispose 后拦截回调', () async {
    final fakeController = _FakeWebViewController();
    _FakeNavigationDelegate? capturedDelegate;
    final events = <String>[];

    final capability = OhosWebViewCapability(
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
      buildWebViewWidget: (controller, {key}) => SizedBox(key: key),
    );
    expect(capability.isAvailable, isTrue);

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

    capturedDelegate!.onPageStarted?.call('https://mail.buaa.edu.cn/');
    capturedDelegate!.onUrlChange?.call(
      const UrlChange(url: 'https://mail.buaa.edu.cn/#setting.security.altpwd'),
    );
    capturedDelegate!.onPageFinished?.call(
      'https://mail.buaa.edu.cn/#setting.security.altpwd',
    );
    expect(events, [
      'start:https://mail.buaa.edu.cn/',
      'url:https://mail.buaa.edu.cn/#setting.security.altpwd',
      'finish:https://mail.buaa.edu.cn/#setting.security.altpwd',
    ]);

    expect(await controller.currentUrl(), 'https://mail.buaa.edu.cn/');
    expect(await controller.runJavaScriptReturningResult('1+1'), '2');
    await controller.runJavaScript('void 0');
    await controller.clearCache();
    await controller.clearLocalStorage();
    expect(fakeController.executedScripts, ['void 0']);
    expect(fakeController.cacheCleared, 1);
    expect(fakeController.localStorageCleared, 1);

    await controller.dispose();
    capturedDelegate!.onPageFinished?.call('https://ignored.invalid/');
    expect(events, hasLength(3));
    expect(await controller.currentUrl(), isNull);
  });

  test('传入 userAgent 时先调用 setUserAgent 再调用 loadRequest，未传时不调用', () async {
    final withUaController = _FakeWebViewController();
    final capabilityWithUa = OhosWebViewCapability(
      createWebViewController: () => withUaController,
      createNavigationDelegate:
          ({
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
    final capabilityWithoutUa = OhosWebViewCapability(
      createWebViewController: () => withoutUaController,
      createNavigationDelegate:
          ({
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

  test('OhosWebViewCapability.clearAllData 清理 Cookie、缓存与本地存储', () async {
    final fakeController = _FakeWebViewController();
    final fakeCookies = _FakeCookieManager();
    final capability = OhosWebViewCapability(
      createWebViewController: () => fakeController,
      createCookieManager: () => fakeCookies,
    );

    await capability.clearAllData();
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
  int cleared = 0;

  @override
  Future<bool> clearCookies() async {
    cleared++;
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
