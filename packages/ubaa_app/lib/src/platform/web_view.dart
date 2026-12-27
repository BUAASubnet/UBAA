import 'package:flutter/widgets.dart';

/// 应用内嵌 WebView 平台能力端口。
///
/// 具体实现由双宿主（`apps/ubaa_flutter` 与 `apps/ubaa_ohos`）按平台注入，
/// 不向 `packages/ubaa_app` 暴露具体插件依赖。
abstract interface class PlatformWebViewCapability {
  /// 当前运行平台是否支持内嵌 WebView。
  bool get isAvailable;

  /// 创建并初始化一个内嵌 WebView 控制器，开始加载 [initialUrl]。
  PlatformWebViewController createController({
    required Uri initialUrl,
    String? userAgent,
    ValueChanged<String>? onPageStarted,
    ValueChanged<String>? onPageFinished,
    ValueChanged<String>? onUrlChanged,
    ValueChanged<int>? onProgress,
    ValueChanged<String>? onWebResourceError,
  });

  /// 清理全局 WebView 持久化数据（Cookie、缓存与本地存储）。
  Future<void> clearAllData();
}

/// 单个内嵌 WebView 实例的控制边界。
abstract interface class PlatformWebViewController {
  /// 构建对应的 WebView 视图组件。
  Widget buildView({Key? key});

  /// 加载指定地址。
  Future<void> loadRequest(Uri uri);

  /// 读取当前页面 URL。
  Future<String?> currentUrl();

  /// 执行 JavaScript 并返回结果。
  Future<Object?> runJavaScriptReturningResult(String javaScript);

  /// 执行不关心返回值的 JavaScript。
  Future<void> runJavaScript(String javaScript);

  /// 清理当前 WebView 缓存。
  Future<void> clearCache();

  /// 清理当前 WebView 本地存储。
  Future<void> clearLocalStorage();

  /// 释放控制器关联的回调与资源。
  Future<void> dispose();
}

/// 不支持内嵌 WebView 平台（如桌面无插件宿主）的安全默认实现。
final class UnavailableWebViewCapability implements PlatformWebViewCapability {
  const UnavailableWebViewCapability();

  @override
  bool get isAvailable => false;

  @override
  PlatformWebViewController createController({
    required Uri initialUrl,
    String? userAgent,
    ValueChanged<String>? onPageStarted,
    ValueChanged<String>? onPageFinished,
    ValueChanged<String>? onUrlChanged,
    ValueChanged<int>? onProgress,
    ValueChanged<String>? onWebResourceError,
  }) => throw UnsupportedError('当前平台不支持内嵌 WebView');

  @override
  Future<void> clearAllData() async {}
}
