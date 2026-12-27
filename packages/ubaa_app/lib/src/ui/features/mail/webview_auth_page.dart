import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/material.dart';
import 'package:ubaa_app/host.dart' show UbaaHostMedia;
import 'package:ubaa_app/platform.dart'
    show PlatformWebViewCapability, PlatformWebViewController;

import '../../shared/feedback.dart' show UbaaFeedback, UbaaFeedbackKind;
import 'access.dart';
import 'format.dart';

const _mailWebmailOrigin = 'https://mail.buaa.edu.cn';
final _mailWebmailEntryUri = Uri.parse('$_mailWebmailOrigin/');
const _mailAltpwdFragment = 'setting.security.altpwd';
const _mailMaxAppPasswords = 6;

@visibleForTesting
bool isMailWebmailOrigin(String? rawUrl) {
  if (rawUrl == null || rawUrl.isEmpty) return false;
  final uri = Uri.tryParse(rawUrl.trim());
  if (uri == null) return false;
  return uri.scheme == 'https' &&
      uri.host.toLowerCase() == 'mail.buaa.edu.cn' &&
      (!uri.hasPort || uri.port == 443);
}

@visibleForTesting
bool isMailCoremailPortalUrl(String? rawUrl) {
  if (!isMailWebmailOrigin(rawUrl)) return false;
  final uri = Uri.parse(rawUrl!.trim());
  return uri.path == '/coremail/XT/index.jsp';
}

@visibleForTesting
bool isCoremailSuccessEnvelope(Object? result) {
  if (result is! Map) return false;
  final code = result['code'];
  if (code is String) return code.trim() == 'S_OK';
  return result['ok'] == true || result['success'] == true;
}

bool _isCoremailStatusToken(String value) {
  final upper = value.trim().toUpperCase();
  return upper == 'S_OK' || upper.startsWith('FA_');
}

String? _validAppPasswordCandidate(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  if (trimmed.isEmpty || _isCoremailStatusToken(trimmed)) return null;
  return trimmed;
}

int? _extractCountFromPayload(Object? payload) {
  if (payload is List) return payload.length;
  if (payload is Map) {
    for (final key in const ['var', 'data', 'items', 'list', 'pwds']) {
      if (!payload.containsKey(key)) continue;
      final value = payload[key];
      if (value is List) return value.length;
      if (value is Map) {
        final nested = _extractCountFromPayload(value);
        if (nested != null) return nested;
      }
    }
  }
  return null;
}

String? _extractPasswordFromPayload(Object? payload) {
  final direct = _validAppPasswordCandidate(payload);
  if (direct != null) return direct;
  if (payload is Map) {
    for (final key in const ['pwd', 'password', 'appPwd', 'passwd', 'value']) {
      final candidate = _validAppPasswordCandidate(payload[key]);
      if (candidate != null) return candidate;
    }
    for (final key in const ['var', 'data', 'result']) {
      if (!payload.containsKey(key)) continue;
      final nested = _extractPasswordFromPayload(payload[key]);
      if (nested != null) return nested;
    }
  }
  return null;
}

@visibleForTesting
int? extractCoremailPasswordCount(Object? result) {
  if (!isCoremailSuccessEnvelope(result)) return null;
  final map = result as Map;
  if (map.containsKey('var')) {
    return _extractCountFromPayload(map['var']);
  }
  return _extractCountFromPayload(map);
}

@visibleForTesting
String? extractCoremailGeneratedPassword(Object? result) {
  if (!isCoremailSuccessEnvelope(result)) return null;
  final map = result as Map;
  if (map.containsKey('var')) {
    final fromVar = _extractPasswordFromPayload(map['var']);
    if (fromVar != null) return fromVar;
  }
  for (final key in const ['data', 'result']) {
    if (!map.containsKey(key)) continue;
    final nested = _extractPasswordFromPayload(map[key]);
    if (nested != null) return nested;
  }
  for (final key in const ['pwd', 'password', 'appPwd', 'passwd', 'value']) {
    final candidate = _validAppPasswordCandidate(map[key]);
    if (candidate != null) return candidate;
  }
  return null;
}

/// 移动四端（Android/iOS/macOS/HarmonyOS）内嵌 WebView 引导生成 UBAA 专用密码页。
///
/// 仅在严格核验 `origin == https://mail.buaa.edu.cn` 后才执行页内引导脚本；
/// 一旦发起 `user:addAppPwd` 绝不自动重试，退出或绑定结束必清空 WebView Cookie 与存储。
class MailWebViewAuthPage extends StatefulWidget {
  const MailWebViewAuthPage({
    super.key,
    required this.access,
    this.initialEmail,
  });

  final MailAccess access;
  final String? initialEmail;

  @override
  State<MailWebViewAuthPage> createState() => _MailWebViewAuthPageState();
}

class _MailWebViewAuthPageState extends State<MailWebViewAuthPage> {
  PlatformWebViewCapability? _webView;
  PlatformWebViewController? _controller;
  String _currentUrl = _mailWebmailEntryUri.toString();
  int _progress = 0;
  bool _inPortal = false;
  bool _navigatedToAltpwd = false;
  bool _busy = false;
  bool _addSubmitted = false;
  bool _addUncertain = false;
  bool _cleanedUp = false;
  String? _bannerMessage;
  bool _bannerIsError = false;
  int _jsSeq = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_controller == null) {
      final capability = UbaaHostMedia.of(context).webView;
      _webView = capability;
      if (capability.isAvailable) {
        _controller = capability.createController(
          initialUrl: _mailWebmailEntryUri,
          onPageStarted: _onUrlUpdated,
          onPageFinished: _onUrlUpdated,
          onUrlChanged: _onUrlUpdated,
          onProgress: (value) {
            if (mounted) setState(() => _progress = value);
          },
          onWebResourceError: (_) {
            if (mounted) {
              setState(() {
                _bannerMessage = '页面加载遇到问题，请检查网络连接或刷新重试';
                _bannerIsError = true;
              });
            }
          },
        );
      }
    }
  }

  @override
  void dispose() {
    unawaited(_cleanupWebViewData());
    super.dispose();
  }

  Future<void> _cleanupWebViewData() async {
    if (_cleanedUp) return;
    _cleanedUp = true;
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      try {
        await controller.clearCache();
      } on Object {
        // 清理失败继续执行全局清理与释放。
      }
      try {
        await controller.clearLocalStorage();
      } on Object {
        // 清理失败继续执行全局清理与释放。
      }
      try {
        await controller.dispose();
      } on Object {
        // 忽略释放异常。
      }
    }
    try {
      await _webView?.clearAllData();
    } on Object {
      // 忽略清理异常。
    }
  }

  void _onUrlUpdated(String url) {
    if (!mounted) return;
    final portal = isMailCoremailPortalUrl(url);
    final changed = url != _currentUrl || portal != _inPortal;
    _currentUrl = url;
    if (portal && !_inPortal) {
      _inPortal = true;
    }
    if (portal && !_navigatedToAltpwd) {
      final parsed = Uri.tryParse(url);
      if (parsed?.fragment != _mailAltpwdFragment) {
        _navigatedToAltpwd = true;
        unawaited(_navigateToAltpwd());
      } else {
        _navigatedToAltpwd = true;
      }
    }
    if (changed) setState(() {});
  }

  Future<void> _navigateToAltpwd() async {
    final controller = _controller;
    if (controller == null) return;
    final current = await controller.currentUrl() ?? _currentUrl;
    if (!isMailCoremailPortalUrl(current)) return;
    try {
      await controller.runJavaScript(
        "window.location.hash = '#$_mailAltpwdFragment';",
      );
    } on Object {
      // 忽略 hash 导航失败，用户仍可在页面内手动切换。
    }
  }

  Future<Map<String, Object?>?> _invokeCoremailCall(
    PlatformWebViewController controller, {
    required String func,
    Map<String, Object?>? params,
  }) async {
    final seq = ++_jsSeq;
    final slot = '__ubaaMailCall_$seq';
    final funcJson = jsonEncode(func);
    final paramsJson = params == null ? 'null' : jsonEncode(params);
    final triggerJs =
        '''
(function() {
  window.$slot = { done: false };
  try {
    if (window.location.origin !== '$_mailWebmailOrigin') {
      window.$slot = { done: true, error: 'origin_mismatch' };
      return;
    }
    if (typeof window.X === 'undefined' || typeof window.X.wmCall !== 'function') {
      window.$slot = { done: true, error: 'wmcall_unavailable' };
      return;
    }
    var finish = function(res) {
      if (window.$slot && window.$slot.done) return;
      var detectedEmail = '';
      try {
        if (window.gMain && typeof window.gMain.uid === 'string') {
          detectedEmail = window.gMain.uid;
        }
      } catch (_) {}
      window.$slot = { done: true, result: res, email: detectedEmail };
    };
    var params = $paramsJson;
    var ret = params === null
      ? window.X.wmCall($funcJson, finish)
      : window.X.wmCall($funcJson, params, finish);
    if (ret && typeof ret.then === 'function') {
      ret.then(finish, function(err) {
        if (window.$slot && window.$slot.done) return;
        window.$slot = { done: true, error: String(err || 'promise_rejected') };
      });
    }
  } catch (e) {
    window.$slot = { done: true, error: String(e || 'exception') };
  }
})();
''';
    await controller.runJavaScript(triggerJs);
    final deadline = DateTime.now().add(const Duration(seconds: 8));
    while (DateTime.now().isBefore(deadline) && mounted) {
      final raw = await controller.runJavaScriptReturningResult(
        'JSON.stringify(window.$slot || null)',
      );
      final parsed = _decodeJsJsonMap(raw);
      if (parsed != null && parsed['done'] == true) {
        unawaited(
          controller
              .runJavaScript('try { delete window.$slot; } catch (_) {}')
              .catchError((Object _) {}),
        );
        return parsed;
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    return null;
  }

  static Map<String, Object?>? _decodeJsJsonMap(Object? raw) {
    if (raw == null) return null;
    if (raw is Map) {
      return raw.cast<String, Object?>();
    }
    var text = raw.toString().trim();
    if (text.isEmpty || text == 'null' || text == 'undefined') return null;
    Object? decoded;
    try {
      decoded = jsonDecode(text);
      if (decoded is String) {
        decoded = jsonDecode(decoded);
      }
    } on FormatException {
      return null;
    }
    return decoded is Map ? decoded.cast<String, Object?>() : null;
  }

  static int? _extractPasswordCount(Object? result) =>
      extractCoremailPasswordCount(result);

  static String? _extractGeneratedPassword(Object? result) =>
      extractCoremailGeneratedPassword(result);

  Future<void> _refreshAltPwdListReadOnly() async {
    final controller = _controller;
    if (controller == null) return;
    final current = await controller.currentUrl() ?? _currentUrl;
    if (!isMailWebmailOrigin(current)) return;
    try {
      await controller.runJavaScript(
        "window.location.hash = '#$_mailAltpwdFragment'; "
        "if (window.X && typeof window.X.wmCall === 'function') { "
        "try { window.X.wmCall('!altpwd'); } catch (_) {} }",
      );
    } on Object {
      // 忽略只读刷新失败。
    }
  }

  Future<void> _generateAndBind() async {
    if (_busy || _addSubmitted) return;
    final controller = _controller;
    if (controller == null) return;
    setState(() {
      _busy = true;
      _bannerMessage = null;
      _bannerIsError = false;
    });
    try {
      final liveUrl = await controller.currentUrl() ?? _currentUrl;
      if (!isMailWebmailOrigin(liveUrl)) {
        if (!mounted) return;
        setState(() {
          _bannerMessage = '当前页面不在北航邮箱安全域名下，请先返回 mail.buaa.edu.cn 完成登录。';
          _bannerIsError = true;
        });
        return;
      }

      // 1. 只读查询已有专用密码列表，检查 6 个上限。
      final listReply = await _invokeCoremailCall(controller, func: '!altpwd');
      if (!mounted) return;
      if (listReply == null || listReply['error'] != null) {
        setState(() {
          _bannerMessage = '尚未检测到专用密码设置接口，请等待页面加载完成或在页面内手动生成后复制绑定。';
          _bannerIsError = true;
        });
        return;
      }
      final existingCount = _extractPasswordCount(listReply['result']);
      if (existingCount == null) {
        setState(() {
          _bannerMessage =
              '无法确认当前已有客户端专用密码数量，为避免超出北航邮箱 $_mailMaxAppPasswords 个上限，请先在当前页面手动核对并生成后复制绑定。';
          _bannerIsError = true;
        });
        return;
      }
      if (existingCount >= _mailMaxAppPasswords) {
        setState(() {
          _bannerMessage =
              '当前已有 $existingCount 个客户端专用密码（已达北航邮箱 $_mailMaxAppPasswords 个上限），请在上方页面删除一条旧密码后再点击一键生成。';
          _bannerIsError = true;
        });
        return;
      }

      // 2. 再次核验 origin，并标记已提交防重边界，单次调用 user:addAppPwd。
      final verifiedUrl = await controller.currentUrl() ?? _currentUrl;
      if (!isMailWebmailOrigin(verifiedUrl)) {
        setState(() {
          _bannerMessage = '页面已离开北航邮箱安全域，已取消生成。';
          _bannerIsError = true;
        });
        return;
      }
      _addSubmitted = true;

      Map<String, Object?>? addReply;
      try {
        addReply = await _invokeCoremailCall(
          controller,
          func: 'user:addAppPwd',
          params: const {'name': 'UBAA', 'logintype': 'default'},
        );
      } on Object {
        addReply = null;
      }
      if (!mounted) return;

      final generatedPassword = addReply == null || addReply['error'] != null
          ? null
          : _extractGeneratedPassword(addReply['result']);
      if (generatedPassword == null || generatedPassword.isEmpty) {
        // 防重底线：已发起 addAppPwd 后结果不明或异常，严禁自动重调，转为只读刷新列表并提示核对。
        _addUncertain = true;
        unawaited(_refreshAltPwdListReadOnly());
        setState(() {
          _bannerMessage =
              '已发起生成 UBAA 专用密码请求，但未能确认返回结果。为避免重复占用 6 个名额，请勿重复生成，请核对上方列表是否已出现 UBAA 项并复制后手动绑定。';
          _bannerIsError = true;
        });
        return;
      }

      final detectedEmail = (addReply?['email'] as String?)?.trim();
      final email =
          (widget.initialEmail?.trim().isNotEmpty == true
              ? widget.initialEmail!.trim()
              : detectedEmail) ??
          '';
      if (email.isEmpty) {
        _addUncertain = true;
        setState(() {
          _bannerMessage = '已生成专用密码但未能识别邮箱地址，请复制页面显示的密码返回手动绑定。';
          _bannerIsError = true;
        });
        return;
      }

      final status = await widget.access.bind(email, generatedPassword);
      if (!mounted) return;
      await _cleanupWebViewData();
      if (!mounted) return;
      UbaaFeedback.show(context, '校园邮箱已绑定', kind: UbaaFeedbackKind.success);
      Navigator.of(context).pop(status);
    } on Object catch (error) {
      if (!mounted) return;
      final issue = mailUiError(error, '邮箱绑定验证失败，请核对邮箱地址或复制密码手动绑定');
      setState(() {
        if (_addSubmitted) _addUncertain = true;
        _bannerMessage = issue.message;
        _bannerIsError = true;
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _closePage() async {
    await _cleanupWebViewData();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final controller = _controller;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_closePage());
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            tooltip: '关闭并清理会话',
            onPressed: _closePage,
            icon: const Icon(Icons.close),
          ),
          title: const Text('网页登录生成专用密码'),
          actions: [
            if (_inPortal)
              IconButton(
                tooltip: '刷新密码列表',
                onPressed: _busy ? null : _refreshAltPwdListReadOnly,
                icon: const Icon(Icons.refresh),
              ),
          ],
          bottom: _progress > 0 && _progress < 100
              ? PreferredSize(
                  preferredSize: const Size.fromHeight(3),
                  child: LinearProgressIndicator(value: _progress / 100),
                )
              : null,
        ),
        body: controller == null
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('当前平台不支持内嵌网页引导，请返回使用浏览器手动获取专用密码。'),
                ),
              )
            : Column(
                children: [
                  if (_bannerMessage case final message?)
                    Container(
                      key: const ValueKey('mail-webview-banner'),
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      color: _bannerIsError
                          ? colors.errorContainer
                          : colors.secondaryContainer,
                      child: Text(
                        message,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: _bannerIsError
                              ? colors.onErrorContainer
                              : colors.onSecondaryContainer,
                        ),
                      ),
                    ),
                  Expanded(
                    child: controller.buildView(
                      key: const ValueKey('mail-webview-surface'),
                    ),
                  ),
                  SafeArea(
                    top: false,
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerHigh,
                        border: Border(
                          top: BorderSide(color: colors.outlineVariant),
                        ),
                      ),
                      child: _inPortal
                          ? Row(
                              children: [
                                Expanded(
                                  child: _addUncertain
                                      ? OutlinedButton.icon(
                                          key: const ValueKey(
                                            'mail-webview-recheck',
                                          ),
                                          onPressed: _refreshAltPwdListReadOnly,
                                          icon: const Icon(Icons.refresh),
                                          label: const Text('刷新列表核对'),
                                        )
                                      : FilledButton.icon(
                                          key: const ValueKey(
                                            'mail-webview-generate',
                                          ),
                                          onPressed: _busy
                                              ? null
                                              : _generateAndBind,
                                          icon: _busy
                                              ? SizedBox(
                                                  width: 16,
                                                  height: 16,
                                                  child:
                                                      CircularProgressIndicator(
                                                        strokeWidth: 2,
                                                        color: colors.onPrimary,
                                                      ),
                                                )
                                              : const Icon(
                                                  Icons.vpn_key_outlined,
                                                  size: 18,
                                                ),
                                          label: Text(
                                            _busy
                                                ? '正在生成并绑定…'
                                                : '一键生成 UBAA 专用密码',
                                          ),
                                        ),
                                ),
                                if (_addUncertain) ...[
                                  const SizedBox(width: 8),
                                  FilledButton(
                                    onPressed: _closePage,
                                    child: const Text('去手动输入'),
                                  ),
                                ],
                              ],
                            )
                          : Row(
                              children: [
                                Icon(
                                  Icons.shield_outlined,
                                  size: 18,
                                  color: colors.primary,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    '请在上方完成北航邮箱登录与二次验证，App 不触碰邮箱主密码；关闭后将自动清空网页登录态。',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
