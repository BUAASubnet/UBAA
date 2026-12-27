import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/material.dart';
import 'package:ubaa_app/host.dart' show UbaaHostMedia;
import 'package:ubaa_app/platform.dart'
    show PlatformWebViewCapability, PlatformWebViewController;

import '../../shared/feedback.dart'
    show UbaaFeedback, UbaaFeedbackKind, UbaaTopFeedbackHost;
import '../../shared/loading.dart' show LoadingGlyph;
import 'access.dart';
import 'format.dart';

const _mailWebmailOrigin = 'https://mail.buaa.edu.cn';
final _mailWebmailEntryUri = Uri.parse('$_mailWebmailOrigin/');
const _mailAltpwdFragment = 'setting.security.altpwd';
const _mailMaxAppPasswords = 6;

/// 北航网页邮箱电脑版标准桌面浏览器 UA（避免移动端 UA 触发 302 跳转至 `/coremail/xphone`）。
@visibleForTesting
const mailDesktopUserAgent =
    'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
    'AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0.0.0 Safari/537.36';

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

/// 从初始邮箱或学号中提取用于预填网页登录 `#uid` 的用户名本地部分。
@visibleForTesting
String? extractMailWebmailLoginUid(String? initialEmail) {
  final raw = initialEmail?.trim();
  if (raw == null || raw.isEmpty) return null;
  final normalized = normalizeBuaaMailAddress(raw);
  if (normalized == null) return null;
  final at = normalized.indexOf('@');
  if (at <= 0) return null;
  return normalized.substring(0, at);
}

bool _hasCoremailFailureStatus(Map<Object?, Object?> map) {
  if (map.containsKey('code')) {
    final code = map['code']?.toString().trim();
    if (code != 'S_OK') return true;
  }
  if (map['ok'] == false || map['success'] == false) return true;
  return false;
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

List<Object?>? _extractAltPwdList(Object? payload) {
  if (payload is List) return payload.cast<Object?>();
  if (payload is Map) {
    if (_hasCoremailFailureStatus(payload)) return null;
    for (final key in const ['var', 'data', 'items', 'list', 'pwds']) {
      if (!payload.containsKey(key)) continue;
      final value = payload[key];
      if (value is List) return value.cast<Object?>();
      if (value is Map) {
        final nested = _extractAltPwdList(value);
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
    if (_hasCoremailFailureStatus(payload)) return null;
    for (final key in const ['var', 'data', 'result']) {
      if (!payload.containsKey(key)) continue;
      final nested = _extractPasswordFromPayload(payload[key]);
      if (nested != null) return nested;
    }
    for (final key in const ['pwd', 'password', 'appPwd', 'passwd', 'value']) {
      final candidate = _validAppPasswordCandidate(payload[key]);
      if (candidate != null) return candidate;
    }
  }
  return null;
}

@visibleForTesting
int? extractCoremailPasswordCount(Object? result) =>
    _extractAltPwdList(result)?.length;

@visibleForTesting
String? extractCoremailGeneratedPassword(Object? result) {
  if (result is Map && _hasCoremailFailureStatus(result)) return null;
  return _extractPasswordFromPayload(result);
}

/// 从 `!altpwd` 返回列表中收集已有条目 `name`（不区分大小写），依次挑选第一个未占用的名称：
/// `UBAA` → `UBAA-2` → `UBAA-3` → ...
@visibleForTesting
String pickNextUbaaAppPasswordName(Object? altpwdResult) {
  final items = _extractAltPwdList(altpwdResult);
  final used = <String>{};
  if (items != null) {
    for (final entry in items) {
      if (entry is Map) {
        final rawName = entry['name'];
        if (rawName is String) {
          final trimmed = rawName.trim();
          if (trimmed.isNotEmpty) used.add(trimmed.toLowerCase());
        }
      }
    }
  }
  if (!used.contains('ubaa')) return 'UBAA';
  for (var i = 2; ; i++) {
    final candidate = 'UBAA-$i';
    if (!used.contains(candidate.toLowerCase())) return candidate;
  }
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
  String? _prefilledLoginUrl;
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
          userAgent: mailDesktopUserAgent,
          onPageStarted: _onUrlUpdated,
          onPageFinished: _onPageFinished,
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

  void _onPageFinished(String url) {
    _onUrlUpdated(url);
    if (!mounted || _inPortal) return;
    if (!isMailWebmailOrigin(url) || isMailCoremailPortalUrl(url)) return;
    final normalizedUrl = url.trim();
    if (_prefilledLoginUrl == normalizedUrl) return;
    final uid = extractMailWebmailLoginUid(widget.initialEmail);
    if (uid == null || uid.isEmpty) return;
    _prefilledLoginUrl = normalizedUrl;
    unawaited(_prefillLoginUid(uid));
  }

  Future<void> _prefillLoginUid(String uid) async {
    final controller = _controller;
    if (controller == null) return;
    final uidJson = jsonEncode(uid);
    // 北航邮箱登录页的 #uid 位于 JS 模板 asideTpl，由异步加载的 login chunk 动态渲染进 DOM；
    // 因此通过有界 MutationObserver + 短轮询等待节点挂载，并在首次填入后监听页面初始化重置，
    // 任一时刻检测到用户手动输入或超出 8 秒即彻底清理退出，绝不触碰其他表单控件。
    final prefillJs =
        '''
(function() {
  try {
    if (window.location.origin !== '$_mailWebmailOrigin') return;
    if (typeof window.__ubaaMailPrefillCleanup === 'function') {
      try { window.__ubaaMailPrefillCleanup(); } catch (_) {}
    }
    var uid = $uidJson;
    var done = false;
    var filled = false;
    var userTouched = false;
    var boundInput = null;
    var observer = null;
    var pollTimer = null;
    var verifyTimer = null;
    var deadlineTimer = null;
    var onUserEdit = function(e) {
      if (e && e.isTrusted) {
        userTouched = true;
        cleanup();
      }
    };
    var cleanup = function() {
      if (done) return;
      done = true;
      if (observer) { try { observer.disconnect(); } catch (_) {} observer = null; }
      if (pollTimer) { clearInterval(pollTimer); pollTimer = null; }
      if (verifyTimer) { clearTimeout(verifyTimer); verifyTimer = null; }
      if (deadlineTimer) { clearTimeout(deadlineTimer); deadlineTimer = null; }
      if (boundInput) {
        try {
          boundInput.removeEventListener('input', onUserEdit);
          boundInput.removeEventListener('keydown', onUserEdit);
        } catch (_) {}
        boundInput = null;
      }
      if (window.__ubaaMailPrefillCleanup === cleanup) {
        try { delete window.__ubaaMailPrefillCleanup; } catch (_) {}
      }
    };
    window.__ubaaMailPrefillCleanup = cleanup;
    var applyValue = function(input) {
      input.value = uid;
      input.dispatchEvent(new Event('input', { bubbles: true }));
      input.dispatchEvent(new Event('change', { bubbles: true }));
    };
    var tryFill = function() {
      if (done || userTouched) return;
      if (window.location.origin !== '$_mailWebmailOrigin') {
        cleanup();
        return;
      }
      var input = document.querySelector('#uid') || document.querySelector('input[name="uid"]');
      if (!input || typeof input.value !== 'string') return;
      if (boundInput !== input) {
        if (boundInput) {
          try {
            boundInput.removeEventListener('input', onUserEdit);
            boundInput.removeEventListener('keydown', onUserEdit);
          } catch (_) {}
        }
        boundInput = input;
        input.addEventListener('input', onUserEdit);
        input.addEventListener('keydown', onUserEdit);
      }
      if (input.value.trim() !== '') {
        if (!filled) cleanup();
        return;
      }
      applyValue(input);
      if (!filled) {
        filled = true;
        verifyTimer = setTimeout(function() {
          if (done || userTouched) return;
          var current = document.querySelector('#uid') || document.querySelector('input[name="uid"]');
          if (current && typeof current.value === 'string' && current.value.trim() === '') {
            applyValue(current);
          }
          cleanup();
        }, 400);
      }
    };
    tryFill();
    if (!done) {
      if (typeof MutationObserver === 'function' && document.documentElement) {
        observer = new MutationObserver(tryFill);
        observer.observe(document.documentElement, { childList: true, subtree: true });
      }
      pollTimer = setInterval(tryFill, 150);
      deadlineTimer = setTimeout(cleanup, 8000);
    }
  } catch (_) {}
})();
''';
    try {
      await controller.runJavaScript(prefillJs);
    } on Object {
      // 预填失败不影响用户在网页内手动输入。
    }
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
    var safeClone = function(val, depth, seen) {
      if (val === null || val === undefined) return null;
      var t = typeof val;
      if (t === 'string' || t === 'number' || t === 'boolean') return val;
      if (t !== 'object' || depth > 6) return undefined;
      for (var i = 0; i < seen.length; i++) {
        if (seen[i] === val) return undefined;
      }
      seen.push(val);
      try {
        if (Array.isArray(val)) {
          var arr = [];
          for (var j = 0; j < val.length; j++) {
            var item = safeClone(val[j], depth + 1, seen);
            if (item !== undefined) arr.push(item);
          }
          return arr;
        }
        var obj = {};
        var keys = Object.keys(val);
        for (var k = 0; k < keys.length; k++) {
          var key = keys[k];
          try {
            var cloned = safeClone(val[key], depth + 1, seen);
            if (cloned !== undefined) obj[key] = cloned;
          } catch (_) {}
        }
        return obj;
      } finally {
        seen.pop();
      }
    };
    var collectAliases = function(src, out, seen) {
      if (!src) return;
      if (typeof src === 'string') {
        var parts = src.split(/[,;\\s]+/);
        for (var i = 0; i < parts.length; i++) {
          var s = parts[i].trim();
          if (s && /@buaa\\.edu\\.cn\$/i.test(s)) {
            var k = s.toLowerCase();
            if (!seen[k]) {
              seen[k] = true;
              out.push(s);
            }
          }
        }
        return;
      }
      if (Array.isArray(src)) {
        for (var j = 0; j < src.length; j++) {
          collectAliases(src[j], out, seen);
        }
        return;
      }
      if (typeof src === 'object') {
        collectAliases(src.email || src.address || src.uid || src.mail, out, seen);
      }
    };
    var readIdentity = function() {
      var detectedEmail = '';
      var aliases = [];
      var seen = {};
      try {
        var sources = [];
        if (window.gMain && typeof window.gMain === 'object') sources.push(window.gMain);
        if (window.X && window.X.U && typeof window.X.U === 'object') sources.push(window.X.U);
        for (var i = 0; i < sources.length; i++) {
          var s = sources[i];
          if (!detectedEmail) {
            if (typeof s.uid === 'string' && s.uid.trim()) detectedEmail = s.uid.trim();
            else if (typeof s.email === 'string' && s.email.trim()) detectedEmail = s.email.trim();
          }
          collectAliases(s.alias, aliases, seen);
          collectAliases(s.aliases, aliases, seen);
          collectAliases(s.aliasList, aliases, seen);
          collectAliases(s.mailAlias, aliases, seen);
          collectAliases(s.aliasMail, aliases, seen);
          collectAliases(s.senders, aliases, seen);
        }
      } catch (_) {}
      return { email: detectedEmail, aliases: aliases };
    };
    var finish = function(res) {
      if (window.$slot && window.$slot.done) return;
      var id = readIdentity();
      window.$slot = {
        done: true,
        result: safeClone(res, 0, []),
        email: id.email,
        aliases: id.aliases
      };
    };
    var fail = function(err) {
      if (window.$slot && window.$slot.done) return;
      var msg = 'promise_rejected';
      try {
        if (typeof err === 'string') msg = err;
        else if (err && typeof err.code === 'string') msg = err.code;
        else if (err && typeof err.message === 'string') msg = err.message;
        else if (err != null) msg = String(err);
      } catch (_) {}
      window.$slot = { done: true, error: msg };
    };
    var params = $paramsJson;
    var ret = params === null
      ? window.X.wmCall($funcJson)
      : window.X.wmCall($funcJson, params);
    if (!ret || typeof ret.then !== 'function') {
      window.$slot = { done: true, error: 'wmcall_not_thenable' };
      return;
    }
    ret.then(finish, fail);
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

  static List<String> _collectCandidateAliases({
    required String primaryEmail,
    required List<Object?> sources,
  }) {
    final primaryKey = primaryEmail.trim().toLowerCase();
    final seen = <String>{primaryKey};
    final result = <String>[];
    void addRaw(Object? raw) {
      if (raw is String) {
        final normalized = normalizeBuaaMailAddress(raw);
        if (normalized != null && seen.add(normalized.toLowerCase())) {
          result.add(normalized);
        }
      } else if (raw is List) {
        for (final item in raw) {
          addRaw(item);
        }
      }
    }

    for (final source in sources) {
      addRaw(source);
    }
    return result;
  }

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

      // 1. 只读查询已有专用密码列表，检查 6 个上限与防重名。
      final listReply = await _invokeCoremailCall(controller, func: '!altpwd');
      if (!mounted) return;
      if (listReply == null || listReply['error'] != null) {
        setState(() {
          _bannerMessage = '尚未检测到专用密码设置接口，请等待页面加载完成或在页面内手动生成后复制绑定。';
          _bannerIsError = true;
        });
        return;
      }
      final existingCount = extractCoremailPasswordCount(listReply['result']);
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
      final appPwdName = pickNextUbaaAppPasswordName(listReply['result']);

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
          params: {'name': appPwdName, 'logintype': 'default'},
        );
      } on Object {
        addReply = null;
      }
      if (!mounted) return;

      final addResult = addReply;
      final generatedPassword = addResult == null || addResult['error'] != null
          ? null
          : extractCoremailGeneratedPassword(addResult['result']);
      if (generatedPassword == null || generatedPassword.isEmpty) {
        // 防重底线：已发起 addAppPwd 后结果不明或异常，严禁自动重调，转为只读刷新列表并提示核对。
        _addUncertain = true;
        unawaited(_refreshAltPwdListReadOnly());
        setState(() {
          _bannerMessage =
              '已发起生成 $appPwdName 专用密码请求，但未能确认返回结果。为避免重复占用 6 个名额，请勿重复生成，请核对上方列表是否已出现 $appPwdName 项并复制后手动绑定。';
          _bannerIsError = true;
        });
        return;
      }

      final initialNormalized = widget.initialEmail?.trim().isNotEmpty == true
          ? normalizeBuaaMailAddress(widget.initialEmail!)
          : null;
      final detectedRaw =
          (addResult?['email'] as String?)?.trim().isNotEmpty == true
          ? (addResult!['email'] as String).trim()
          : (listReply['email'] as String?)?.trim();
      final detectedNormalized = detectedRaw != null && detectedRaw.isNotEmpty
          ? normalizeBuaaMailAddress(detectedRaw)
          : null;
      final email = initialNormalized ?? detectedNormalized ?? '';
      if (email.isEmpty) {
        _addUncertain = true;
        setState(() {
          _bannerMessage = '已生成专用密码但未能识别邮箱地址，请复制页面显示的密码返回手动绑定。';
          _bannerIsError = true;
        });
        return;
      }

      var status = await widget.access.bind(email, generatedPassword);
      if (!mounted) return;

      // 顺手静默校验并保存网页环境提取到的其它 @buaa.edu.cn 别名（单条失败忽略，不阻断主绑定）。
      final candidateAliases = _collectCandidateAliases(
        primaryEmail: status.email ?? email,
        sources: [
          addResult?['aliases'],
          listReply['aliases'],
          if (detectedNormalized != null) detectedNormalized,
        ],
      );
      for (final alias in candidateAliases) {
        try {
          status = await widget.access.addAlias(alias);
        } on Object {
          // 单条别名保存失败不影响主绑定成功。
        }
      }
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
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('网页登录生成专用密码'),
              Row(
                children: [
                  Icon(
                    Icons.lock_outline_rounded,
                    size: 12,
                    color: colors.onSurfaceVariant,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    'mail.buaa.edu.cn',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ],
          ),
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
        body: UbaaTopFeedbackHost(
          child: controller == null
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
                          horizontal: 16,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: _bannerIsError
                              ? colors.errorContainer
                              : colors.secondaryContainer,
                          border: Border(
                            bottom: BorderSide(
                              color: colors.outlineVariant.withValues(
                                alpha: 0.6,
                              ),
                            ),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Padding(
                              padding: const EdgeInsets.only(top: 1),
                              child: Icon(
                                _bannerIsError
                                    ? Icons.error_outline_rounded
                                    : Icons.info_outline_rounded,
                                size: 17,
                                color: _bannerIsError
                                    ? colors.onErrorContainer
                                    : colors.onSecondaryContainer,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                message,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: _bannerIsError
                                      ? colors.onErrorContainer
                                      : colors.onSecondaryContainer,
                                  height: 1.45,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    Expanded(
                      child: controller.buildView(
                        key: const ValueKey('mail-webview-surface'),
                      ),
                    ),
                    Container(
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerLow,
                        border: Border(
                          top: BorderSide(color: colors.outlineVariant),
                        ),
                      ),
                      child: SafeArea(
                        top: false,
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                          child: _inPortal
                              ? Row(
                                  children: [
                                    Expanded(
                                      child: _addUncertain
                                          ? OutlinedButton.icon(
                                              key: const ValueKey(
                                                'mail-webview-recheck',
                                              ),
                                              onPressed:
                                                  _refreshAltPwdListReadOnly,
                                              icon: const Icon(
                                                Icons.refresh_rounded,
                                                size: 18,
                                              ),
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
                                                  ? LoadingGlyph(
                                                      dimension: 16,
                                                      color: colors.onPrimary,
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
                                      const SizedBox(width: 10),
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
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        '请在上方完成北航邮箱登录与二次验证，App 不触碰邮箱主密码；关闭后将自动清空网页登录态。',
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: colors.onSurfaceVariant,
                                              height: 1.4,
                                            ),
                                      ),
                                    ),
                                  ],
                                ),
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}
