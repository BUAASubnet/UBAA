import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:ubaa_app/platform.dart';
import 'package:webview_flutter/webview_flutter.dart';

/// 仅在官方 `webview_flutter` 原生支持的移动与 macOS 平台启用内嵌 WebView，
/// Windows / Linux 等平台统一降级为 [UnavailableWebViewCapability]。
PlatformWebViewCapability createFlutterWebViewCapability({
  String? operatingSystem,
}) => switch (operatingSystem ?? Platform.operatingSystem) {
  'android' || 'ios' || 'macos' => const FlutterWebViewCapability(),
  _ => const UnavailableWebViewCapability(),
};

typedef WebViewNavigationDelegateFactory = NavigationDelegate Function({
  void Function(String url)? onPageStarted,
  void Function(String url)? onPageFinished,
  void Function(int progress)? onProgress,
  void Function(WebResourceError error)? onWebResourceError,
  void Function(UrlChange change)? onUrlChange,
});

typedef WebViewWidgetBuilder = Widget Function(
  WebViewController controller, {
  Key? key,
});

final class FlutterWebViewCapability implements PlatformWebViewCapability {
  const FlutterWebViewCapability({
    this.createWebViewController,
    this.createCookieManager,
    this.createNavigationDelegate,
    this.buildWebViewWidget,
  });

  final WebViewController Function()? createWebViewController;
  final WebViewCookieManager Function()? createCookieManager;
  final WebViewNavigationDelegateFactory? createNavigationDelegate;
  final WebViewWidgetBuilder? buildWebViewWidget;

  @override
  bool get isAvailable => true;

  @override
  PlatformWebViewController createController({
    required Uri initialUrl,
    String? userAgent,
    ValueChanged<String>? onPageStarted,
    ValueChanged<String>? onPageFinished,
    ValueChanged<String>? onUrlChanged,
    ValueChanged<int>? onProgress,
    ValueChanged<String>? onWebResourceError,
  }) => _FlutterWebViewController(
    controller: (createWebViewController ?? WebViewController.new)(),
    initialUrl: initialUrl,
    userAgent: userAgent,
    createNavigationDelegate:
        createNavigationDelegate ?? _defaultNavigationDelegate,
    buildWidget: buildWebViewWidget ?? _defaultWebViewWidget,
    onPageStarted: onPageStarted,
    onPageFinished: onPageFinished,
    onUrlChanged: onUrlChanged,
    onProgress: onProgress,
    onWebResourceError: onWebResourceError,
  );

  @override
  Future<void> clearAllData() async {
    Object? firstError;
    StackTrace? firstStackTrace;

    Future<void> runStep(Future<void> Function() step) async {
      try {
        await step();
      } on Object catch (error, stackTrace) {
        firstError ??= error;
        firstStackTrace ??= stackTrace;
      }
    }

    await runStep(
      () => (createCookieManager ?? WebViewCookieManager.new)().clearCookies(),
    );
    WebViewController? controller;
    await runStep(() async {
      controller = (createWebViewController ?? WebViewController.new)();
    });
    if (controller case final active?) {
      await runStep(active.clearCache);
      await runStep(active.clearLocalStorage);
    }
    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStackTrace!);
    }
  }
}

NavigationDelegate _defaultNavigationDelegate({
  void Function(String url)? onPageStarted,
  void Function(String url)? onPageFinished,
  void Function(int progress)? onProgress,
  void Function(WebResourceError error)? onWebResourceError,
  void Function(UrlChange change)? onUrlChange,
}) => NavigationDelegate(
  onPageStarted: onPageStarted,
  onPageFinished: onPageFinished,
  onProgress: onProgress,
  onWebResourceError: onWebResourceError,
  onUrlChange: onUrlChange,
);

Widget _defaultWebViewWidget(WebViewController controller, {Key? key}) =>
    WebViewWidget(key: key, controller: controller);

final class _FlutterWebViewController implements PlatformWebViewController {
  _FlutterWebViewController({
    required this._controller,
    required Uri initialUrl,
    String? userAgent,
    required WebViewNavigationDelegateFactory createNavigationDelegate,
    required this._buildWidget,
    this._onPageStarted,
    this._onPageFinished,
    this._onUrlChanged,
    this._onProgress,
    this._onWebResourceError,
  }) {
    unawaited(_initialize(initialUrl, userAgent, createNavigationDelegate));
  }

  final WebViewController _controller;
  final WebViewWidgetBuilder _buildWidget;
  ValueChanged<String>? _onPageStarted;
  ValueChanged<String>? _onPageFinished;
  ValueChanged<String>? _onUrlChanged;
  ValueChanged<int>? _onProgress;
  ValueChanged<String>? _onWebResourceError;
  bool _disposed = false;

  Future<void> _initialize(
    Uri initialUrl,
    String? userAgent,
    WebViewNavigationDelegateFactory createNavigationDelegate,
  ) async {
    try {
      await _controller.setJavaScriptMode(JavaScriptMode.unrestricted);
      if (_disposed) return;
      final delegate = createNavigationDelegate(
        onPageStarted: _onPageStarted == null
            ? null
            : (url) => _onPageStarted?.call(url),
        onPageFinished: _onPageFinished == null
            ? null
            : (url) => _onPageFinished?.call(url),
        onUrlChange: _onUrlChanged == null
            ? null
            : (change) {
                final url = change.url;
                if (url != null) _onUrlChanged?.call(url);
              },
        onProgress: _onProgress == null
            ? null
            : (progress) => _onProgress?.call(progress),
        onWebResourceError: _onWebResourceError == null
            ? null
            : (error) {
                if (error.isForMainFrame != false) {
                  _onWebResourceError?.call(error.description);
                }
              },
      );
      await _controller.setNavigationDelegate(delegate);
      if (_disposed) return;
      if (userAgent != null && userAgent.isNotEmpty) {
        await _controller.setUserAgent(userAgent);
        if (_disposed) return;
      }
      await _controller.loadRequest(initialUrl);
    } on Object catch (error) {
      if (!_disposed) {
        _onWebResourceError?.call(error.toString());
      }
    }
  }

  @override
  Widget buildView({Key? key}) =>
      _disposed ? const SizedBox.shrink() : _buildWidget(_controller, key: key);

  @override
  Future<void> loadRequest(Uri uri) async {
    if (_disposed) return;
    await _controller.loadRequest(uri);
  }

  @override
  Future<String?> currentUrl() async {
    if (_disposed) return null;
    return _controller.currentUrl();
  }

  @override
  Future<Object?> runJavaScriptReturningResult(String javaScript) async {
    if (_disposed) return null;
    return _controller.runJavaScriptReturningResult(javaScript);
  }

  @override
  Future<void> runJavaScript(String javaScript) async {
    if (_disposed) return;
    await _controller.runJavaScript(javaScript);
  }

  @override
  Future<void> clearCache() async {
    if (_disposed) return;
    await _controller.clearCache();
  }

  @override
  Future<void> clearLocalStorage() async {
    if (_disposed) return;
    await _controller.clearLocalStorage();
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _onPageStarted = null;
    _onPageFinished = null;
    _onUrlChanged = null;
    _onProgress = null;
    _onWebResourceError = null;
  }
}
