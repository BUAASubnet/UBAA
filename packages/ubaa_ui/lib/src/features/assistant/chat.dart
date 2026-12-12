import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../shared/loading.dart';
import '../../theme.dart';
import 'chat_message.dart';
import 'settings.dart';

class AiChatPage extends StatefulWidget {
  const AiChatPage({required this.service, super.key});
  final AiService service;

  @override
  State<AiChatPage> createState() => _AiChatPageState();
}

class _Turn {
  _Turn(this.prompt, this.model);
  final String prompt, model;
  final answer = StringBuffer();
  String? error;
  bool stopped = false;
}

class _AiChatPageState extends State<AiChatPage> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _turns = <_Turn>[];
  StreamSubscription<String>? _subscription;
  late Future<List<AiModelProfile>> _profiles = widget.service.profiles();
  bool _follow = true;

  @override
  void didUpdateWidget(AiChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service == widget.service) return;
    _cancel();
    _turns.clear();
    _input.clear();
    _follow = true;
    _profiles = widget.service.profiles();
  }

  @override
  void dispose() {
    _cancel();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _reload() {
    setState(() {
      _profiles = widget.service.profiles();
    });
  }

  Future<void> _settings() async {
    final service = widget.service;
    final chatRoute = ModalRoute.of(context);
    FocusScope.of(context).unfocus();
    _stop();
    await Navigator.of(context).push<void>(
      MaterialPageRoute(builder: (_) => AiSettingsPage(service: service)),
    );
    // 注销时设置页和助手一起退栈，退出动画期间助手仍然挂载。
    if (mounted && chatRoute?.isCurrent == true && service == widget.service) {
      _reload();
    }
  }

  void _send(AiModelProfile profile) {
    final prompt = _input.text.trim();
    if (_subscription != null || prompt.isEmpty) return;
    final turn = _Turn(prompt, profile.model);
    _input.clear();
    setState(() {
      _turns.add(turn);
      _follow = true;
    });
    try {
      _subscription = widget.service
          .chat(prompt)
          .listen(
            (chunk) => setState(() => turn.answer.write(chunk)),
            onError: (Object error) => _finish(turn, error),
            onDone: () => _finish(turn),
            cancelOnError: true,
          );
    } on Object catch (error) {
      _finish(turn, error);
    }
  }

  void _finish(_Turn turn, [Object? error]) {
    setState(() {
      _subscription = null;
      if (error != null) {
        turn.error = error is AiException ? error.message : '回答中断，请重新提问';
      } else if (turn.answer.toString().trim().isEmpty) {
        turn.error = '没有收到回答，请重新提问';
      }
    });
  }

  void _cancel() {
    unawaited(_subscription?.cancel());
    _subscription = null;
  }

  void _stop() {
    if (_subscription == null) return;
    _cancel();
    setState(() => _turns.last.stopped = true);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('UBAA 助手'),
      actions: [
        IconButton(
          tooltip: '模型服务',
          onPressed: _settings,
          icon: const Icon(Icons.tune_outlined),
        ),
      ],
    ),
    body: SafeArea(
      top: false,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 840),
          child: FutureBuilder<List<AiModelProfile>>(
            future: _profiles,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(child: LoadingPlaceholder());
              }
              if (snapshot.error case final error?) {
                return _notice(
                  icon: Icons.error_outline,
                  title: error is AiException ? error.message : '无法读取模型服务',
                  action: FilledButton.tonal(
                    onPressed: _reload,
                    child: const Text('重试'),
                  ),
                );
              }
              final profile = snapshot.requireData.firstOrNull;
              if (profile == null) {
                return _notice(
                  icon: Icons.tune_outlined,
                  title: '先添加一个模型服务',
                  description: '设置服务地址、模型名称和 API 密钥后，就可以向助手提问。',
                  action: FilledButton.icon(
                    onPressed: _settings,
                    icon: const Icon(Icons.add),
                    label: const Text('设置模型服务'),
                  ),
                );
              }
              return _conversation(profile);
            },
          ),
        ),
      ),
    ),
  );

  Widget _notice({
    required IconData icon,
    required String title,
    String? description,
    Widget? action,
  }) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 40, color: theme.colorScheme.primary),
            const SizedBox(height: 16),
            Text(
              title,
              style: theme.textTheme.titleLarge,
              textAlign: TextAlign.center,
            ),
            if (description != null) ...[
              const SizedBox(height: 8),
              Text(
                description,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (action != null) ...[const SizedBox(height: 20), action],
          ],
        ),
      ),
    );
  }

  Widget _conversation(AiModelProfile profile) => Column(
    children: [
      Expanded(
        child: _turns.isEmpty
            ? _notice(
                icon: Icons.auto_awesome_outlined,
                title: '有什么想问的？',
                description: '每次提问只发送本次输入。请勿填写密码、验证码等敏感信息。',
              )
            : _messages(),
      ),
      _composer(profile),
    ],
  );

  Widget _messages() => LayoutBuilder(
    builder: (context, constraints) {
      // 用户上翻时保留阅读位置；在底部时也跟随键盘和输入框高度变化。
      if (_follow) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_follow &&
              _scroll.hasClients &&
              _scroll.position.extentAfter > 0) {
            _scroll.jumpTo(_scroll.position.maxScrollExtent);
          }
        });
      }
      return NotificationListener<ScrollUpdateNotification>(
        onNotification: (event) {
          if (event.depth == 0) _follow = event.metrics.extentAfter < 2;
          return false;
        },
        child: SingleChildScrollView(
          controller: _scroll,
          padding: EdgeInsets.symmetric(
            horizontal: UbaaTheme.pagePadding(constraints.maxWidth),
            vertical: 12,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final turn in _turns)
                AiChatMessage(
                  prompt: turn.prompt,
                  model: turn.model,
                  answer: turn.answer.toString(),
                  generating: turn == _turns.last && _subscription != null,
                  stopped: turn.stopped,
                  error: turn.error,
                ),
            ],
          ),
        ),
      );
    },
  );

  Widget _composer(AiModelProfile profile) {
    final theme = Theme.of(context);
    final generating = _subscription != null;
    final hint = switch (theme.platform) {
      TargetPlatform.macOS => '输入消息，⌘ + Enter 发送',
      TargetPlatform.linux || TargetPlatform.windows => '输入消息，Ctrl + Enter 发送',
      _ => '输入消息',
    };
    void send() => _send(profile);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: CallbackShortcuts(
                  bindings: {
                    const SingleActivator(
                      LogicalKeyboardKey.enter,
                      control: true,
                    ): send,
                    const SingleActivator(LogicalKeyboardKey.enter, meta: true):
                        send,
                  },
                  child: TextField(
                    controller: _input,
                    keyboardType: TextInputType.multiline,
                    textInputAction: TextInputAction.newline,
                    minLines: 1,
                    maxLines: 4,
                    decoration: InputDecoration(hintText: hint),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              if (generating)
                IconButton.filledTonal(
                  tooltip: '停止生成',
                  onPressed: _stop,
                  icon: const Icon(Icons.stop_rounded),
                )
              else
                ValueListenableBuilder(
                  valueListenable: _input,
                  builder: (context, value, _) => IconButton.filled(
                    tooltip: '发送',
                    onPressed: value.text.trim().isEmpty ? null : send,
                    icon: const Icon(Icons.arrow_upward_rounded),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            '${profile.name} · ${profile.model}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
