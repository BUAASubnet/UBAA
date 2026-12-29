import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_app/domain.dart';
import 'package:ubaa_app/ui.dart';

/// 桌面 runner 已核对发起者。只使用子进程私有管道，不启动主应用、插件或 Rust SDK。
Future<void> runCommandAuth() async {
  try {
    if (!(Platform.isWindows || Platform.isMacOS || Platform.isLinux) ||
        stdioType(stdin) != StdioType.pipe ||
        stdioType(stdout) != StdioType.pipe) {
      exit(7);
    }
    WidgetsFlutterBinding.ensureInitialized();
    await for (final line
        in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
      final message = jsonDecode(line) as Map<String, dynamic>;
      runApp(
        CommandAuthWindow.fromMessage(
          message,
          (reply) => unawaited(_send(reply)),
        ),
      );
    }
    exit(0);
  } on Object {
    // 解析异常可能含输入片段，禁止将其写入任何输出。
    exit(7);
  }
}

Future<void> _send(Map<String, Object> reply) async {
  try {
    stdout.add(utf8.encode('${jsonEncode(reply)}\n'));
    await stdout.flush();
  } on Object {
    exit(7);
  }
}

class CommandAuthWindow extends StatefulWidget {
  CommandAuthWindow._({required this.onReply, this.login, this.verification})
    : super(key: UniqueKey());

  factory CommandAuthWindow.fromMessage(
    Map<String, dynamic> message,
    ValueChanged<Map<String, Object>> onReply,
  ) {
    switch (message) {
      case {
        'kind': 'login',
        'owner': String? owner,
        'reauth': bool reauth,
        'consent': {
          'remember': bool remember,
          'auto_login': bool autoLogin,
          'captcha_in_chat': bool captchaInChat,
        },
      }:
        return CommandAuthWindow._(
          onReply: onReply,
          login: (
            owner: owner,
            reauth: reauth,
            remember: remember,
            autoLogin: autoLogin,
            captchaInChat: captchaInChat,
          ),
        );
      case {
            'kind': 'captcha',
            'route': String route,
            'width': int width,
            'height': int height,
            'rgba': String pixels,
          }
          when width > 0 && height > 0 && width <= 1024 && height <= 1024:
        final rgba = base64Decode(pixels);
        if (rgba.length != width * height * 4) throw const FormatException();
        return CommandAuthWindow._(
          onReply: onReply,
          verification: LoginRouteVerification(
            route: switch (route) {
              'direct' => ConnectionMode.direct,
              'webvpn' => ConnectionMode.webVpn,
              _ => throw const FormatException(),
            },
            status: LoginRouteVerificationStatus.captchaRequired,
            frame: CaptchaPixelFrame(width: width, height: height, rgba: rgba),
            error: message['rejected'] == true
                ? const UiError(
                    code: UbaaErrorCode.authenticationRequired,
                    title: '验证未通过',
                    message: '验证未通过，请输入新图片中的验证码。',
                  )
                : null,
          ),
        );
      default:
        throw const FormatException();
    }
  }

  final ({
    String? owner,
    bool reauth,
    bool remember,
    bool autoLogin,
    bool captchaInChat,
  })?
  login;
  final LoginRouteVerification? verification;
  final ValueChanged<Map<String, Object>> onReply;

  @override
  State<CommandAuthWindow> createState() => _CommandAuthWindowState();
}

class _CommandAuthWindowState extends State<CommandAuthWindow> {
  bool _busy = false;
  String _answer = '';

  void _reply(Map<String, Object> reply) {
    if (_busy) return;
    setState(() {
      _busy = true;
      _answer = '';
    });
    widget.onReply(reply);
  }

  void _cancel() => _reply({'action': 'cancel'});

  @override
  void dispose() {
    widget.verification?.frame?.release();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final login = widget.login;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'UBAA 命令验证',
      locale: UbaaTheme.locale,
      supportedLocales: UbaaTheme.supportedLocales,
      localizationsDelegates: UbaaTheme.localizationsDelegates,
      theme: UbaaTheme.light(),
      darkTheme: UbaaTheme.dark(),
      home: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): _cancel},
        child: login != null
            ? UbaaCommandLogin(
                owner: login.owner,
                reauth: login.reauth,
                remember: login.remember,
                autoLogin: login.autoLogin,
                captchaInChat: login.captchaInChat,
                busy: _busy,
                onCancel: _cancel,
                onSubmit:
                    (
                      username,
                      password, {
                      required remember,
                      required autoLogin,
                      required captchaInChat,
                    }) => _reply({
                      'action': 'login',
                      'username': username,
                      'password': password,
                      'consent': {
                        'remember': remember,
                        'auto_login': autoLogin,
                        'captcha_in_chat': captchaInChat,
                      },
                    }),
              )
            : Scaffold(
                body: UbaaCaptchaDialog(
                  title: '${widget.verification!.route.label} 登录验证',
                  verification: widget.verification!.withAnswer(_answer),
                  isLoading: _busy,
                  onAnswerChanged: (text) => setState(() => _answer = text),
                  onRefresh: () => _reply({'action': 'refresh'}),
                  onSubmit: () =>
                      _reply({'action': 'answer', 'answer': _answer.trim()}),
                  onCancel: _cancel,
                ),
              ),
      ),
    );
  }
}
