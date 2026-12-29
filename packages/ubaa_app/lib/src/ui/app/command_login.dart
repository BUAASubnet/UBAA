part of 'login.dart';

/// CLI 与 MCP 的本机授权表单。只接收是否已保存的标记，不回填保险箱中的密码。
class UbaaCommandLogin extends StatefulWidget {
  const UbaaCommandLogin({
    super.key,
    required this.owner,
    required this.remember,
    required this.autoLogin,
    required this.captchaInChat,
    required this.reauth,
    required this.busy,
    required this.onSubmit,
    required this.onCancel,
  });

  final String? owner;
  final bool remember;
  final bool autoLogin;
  final bool captchaInChat;
  final bool reauth;
  final bool busy;
  final void Function(
    String username,
    String password, {
    required bool remember,
    required bool autoLogin,
    required bool captchaInChat,
  })
  onSubmit;
  final VoidCallback onCancel;

  @override
  State<UbaaCommandLogin> createState() => _UbaaCommandLoginState();
}

class _UbaaCommandLoginState extends State<UbaaCommandLogin> {
  late final _username = TextEditingController(text: widget.owner);
  final _password = TextEditingController();
  late bool _remember = widget.remember;
  late bool _autoLogin = widget.autoLogin;
  late bool _chat = widget.captchaInChat;
  bool _hidden = true;

  bool get _useSaved => widget.remember && _password.text.isEmpty;
  bool get _canSubmit =>
      !widget.busy &&
      _username.text.trim().isNotEmpty &&
      (_password.text.isNotEmpty || _useSaved);

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _submit() {
    if (!_canSubmit) return;
    widget.onSubmit(
      _username.text.trim(),
      _password.text,
      remember: _remember,
      autoLogin: _autoLogin,
      captchaInChat: _chat,
    );
    _password.clear();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final note = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(child: UiAppIcon(size: 64)),
                  const SizedBox(height: 16),
                  Text(
                    widget.reauth ? '验证当前账号' : 'UBAA 登录',
                    style: theme.textTheme.headlineMedium,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '本机 CLI 和 MCP 共用此登录，桌面应用不受影响。',
                    style: note,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 28),
                  TextField(
                    controller: _username,
                    readOnly: widget.owner != null,
                    autofocus: widget.owner == null,
                    enabled: !widget.busy,
                    autocorrect: false,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: '学号'),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: _password,
                    enabled: !widget.busy,
                    autofocus: widget.owner != null,
                    obscureText: _hidden,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    textInputAction: TextInputAction.done,
                    decoration: _passwordDecoration(
                      hidden: _hidden,
                      saved: widget.remember,
                      toggle: widget.busy
                          ? null
                          : () => setState(() => _hidden = !_hidden),
                    ),
                    onChanged: (_) => setState(() {}),
                    onSubmitted: (_) => _submit(),
                  ),
                  if (!widget.reauth) ...[
                    const SizedBox(height: 10),
                    _LoginOptions(
                      rememberPassword: _remember,
                      autoLogin: _autoLogin,
                      enabled: !widget.busy,
                      persistenceAvailable: true,
                      onRememberPasswordChanged: (value) => setState(() {
                        _remember = value;
                        if (!value) _autoLogin = false;
                      }),
                      onAutoLoginChanged: (value) => setState(() {
                        _autoLogin = value;
                        if (value) _remember = true;
                      }),
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: _LoginOption(
                        label: '在 MCP 对话中显示验证码',
                        value: _chat,
                        enabled: !widget.busy,
                        onChanged: (value) => setState(() => _chat = value),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.only(left: 30),
                      child: Text('开启后，客户端可能把图片发给模型服务。', style: note),
                    ),
                  ],
                  const SizedBox(height: 24),
                  SizedBox(
                    height: 48,
                    child: FilledButton(
                      onPressed: _canSubmit ? _submit : null,
                      child: widget.busy
                          ? LoadingGlyph(color: theme.colorScheme.onPrimary)
                          : Text(
                              _useSaved
                                  ? '使用已保存的密码继续'
                                  : widget.reauth
                                  ? '继续验证'
                                  : '登录',
                            ),
                    ),
                  ),
                  const SizedBox(height: 4),
                  TextButton(
                    onPressed: widget.busy ? null : widget.onCancel,
                    child: const Text('取消'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
