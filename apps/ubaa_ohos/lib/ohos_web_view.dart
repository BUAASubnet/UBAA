import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:ubaa_app/platform.dart';
import 'package:webview_flutter/webview_flutter.dart';

typedef OhosWebViewNavigationDelegateFactory =
    NavigationDelegate Function({
      void Function(String url)? onPageStarted,
      void Function(String url)? onPageFinished,
      void Function(int progress)? onProgress,
      void Function(WebResourceError error)? onWebResourceError,
      void Function(UrlChange change)? onUrlChange,
    });

typedef OhosWebViewWidgetBuilder =
    Widget Function(WebViewController controller, {Key? key});

/// HarmonyOS 宿主的内嵌 WebView 能力，基于成对引入的
/// `webview_flutter` + `webview_flutter_ohos`。
final class OhosWebViewCapability implements PlatformWebViewCapability {
  const OhosWebViewCapability({
    this.createWebViewController,
    this.createCookieManager,
    this.createNavigationDelegate,
    this.buildWebViewWidget,
  });

  final WebViewController Function()? createWebViewController;
  final WebViewCookieManager Function()? createCookieManager;
  final OhosWebViewNavigationDelegateFactory? createNavigationDelegate;
  final OhosWebViewWidgetBuilder? buildWebViewWidget;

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
  }) => _OhosWebViewController(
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

final class _OhosWebViewController implements PlatformWebViewController {
  _OhosWebViewController({
    required this._controller,
    required Uri initialUrl,
    String? userAgent,
    required OhosWebViewNavigationDelegateFactory createNavigationDelegate,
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
  final OhosWebViewWidgetBuilder _buildWidget;
  ValueChanged<String>? _onPageStarted;
  ValueChanged<String>? _onPageFinished;
  ValueChanged<String>? _onUrlChanged;
  ValueChanged<int>? _onProgress;
  ValueChanged<String>? _onWebResourceError;
  bool _disposed = false;

  Future<void> _initialize(
    Uri initialUrl,
    String? userAgent,
    OhosWebViewNavigationDelegateFactory createNavigationDelegate,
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
