import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../common/section.dart';
import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/form_page.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/loading.dart';
import '../../theme.dart';
import 'memory_editor.dart';

class AiMemoriesPage extends StatefulWidget {
  const AiMemoriesPage({
    required this.service,
    required this.generation,
    super.key,
  });
  final AiMemoryService service;
  final ValueListenable<int> generation;
  @override
  State<AiMemoriesPage> createState() => _AiMemoriesPageState();
}

class _AiMemoriesPageState extends State<AiMemoriesPage> {
  AiMemorySnapshot? _data;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload([
    Future<void> Function()? write,
    String? success,
  ]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    String? completed;
    try {
      if (write != null) {
        await write();
        completed = success;
      }
      if (!mounted) return;
      final data = await widget.service.read();
      if (mounted) _data = data;
    } on Object catch (error) {
      _data = null;
      final message = error is AiException ? error.message : '无法访问个人记忆，请重试';
      _error = completed == null ? message : '$completed。$message';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool get _current => mounted && ModalRoute.isCurrentOf(context) == true;

  Future<bool> _confirm(
    String title,
    String message,
    String action, {
    bool danger = false,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => UiScopeBoundary(
          generation: widget.generation,
          child: AlertDialog(
            scrollable: true,
            title: Text(title),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('取消'),
              ),
              FilledButton(
                style: danger ? uiDangerButtonStyle(context) : null,
                onPressed: () => Navigator.pop(context, true),
                child: Text(action),
              ),
            ],
          ),
        ),
      ) ==
      true;

  Future<void> _toggle(bool value) async {
    if (value &&
        !await _confirm(
          '启用个人记忆？',
          '偏好、目标和学习经历按账号加密保存在本机。普通对话中，明确要求记住的个人原话可直接保存，推断内容须逐次确认。选择本轮参考的类别和主题后，所选模型服务可收到匹配的最新记忆正文，最多 1 条。\n\n临时对话不读写个人记忆。关闭后停止使用，已有记录仍可查看和删除。',
          '同意并启用',
        )) {
      return;
    }
    if (_current) {
      await _reload(
        () => widget.service.setEnabled(value),
        value ? null : '个人记忆已关闭',
      );
    }
  }

  Future<void> _delete([AiMemory? item]) async {
    final confirmed = await _confirm(
      item == null ? '清空个人记忆？' : '删除这条记忆？',
      item == null
          ? '将清空当前账号的全部个人记忆。此操作不删除对话，也不改变记忆开关。清空后无法恢复。'
          : '删除后无法恢复，不影响其他记忆和对话。',
      item == null ? '确认清空' : '确认删除',
      danger: true,
    );
    if (!confirmed || !_current) return;
    await _reload(
      () => item == null
          ? widget.service.clear()
          : widget.service.delete(item.id),
      item == null ? '个人记忆已清空' : null,
    );
  }

  Future<void> _edit([AiMemory? item]) async {
    final saved = await showUiPage<bool>(
      context,
      builder: (_) => UiScopeBoundary(
        generation: widget.generation,
        child: AiMemoryEditor(service: widget.service, item: item),
      ),
    );
    if (_current && saved == true) await _reload();
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    return Scaffold(
      appBar: AppBar(
        title: const Text('个人记忆'),
        actions: [
          if (data != null && data.items.isNotEmpty)
            IconButton(
              tooltip: '清空记忆',
              onPressed: _busy ? null : _delete,
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 840),
            child: _error != null
                ? SingleChildScrollView(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      children: [
                        Text(_error!),
                        const SizedBox(height: 12),
                        Wrap(
                          alignment: WrapAlignment.center,
                          spacing: 8,
                          children: [
                            TextButton(
                              onPressed: _reload,
                              child: const Text('重试'),
                            ),
                            TextButton(
                              onPressed: () => _toggle(false),
                              child: const Text('关闭个人记忆'),
                            ),
                            TextButton(
                              onPressed: _delete,
                              child: const Text('清空记忆'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  )
                : data == null
                ? const LoadingPlaceholder()
                : _list(data),
          ),
        ),
      ),
    );
  }

  Widget _list(AiMemorySnapshot data) => ListView(
    padding: EdgeInsets.all(
      UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width),
    ),
    children: [
      Card(
        child: SwitchListTile.adaptive(
          value: data.enabled,
          onChanged: _busy ? null : _toggle,
          title: const Text('使用个人记忆'),
          subtitle: Text(
            data.enabled
                ? '允许普通对话使用相关记忆，临时对话不读写记忆。'
                : '已关闭。已有记忆仍可查看和删除，不会用于对话。',
          ),
        ),
      ),
      const SizedBox(height: 16),
      UiSectionHeader(
        title: '本机记忆',
        subtitle: '按账号加密保存。请勿记录密码、验证码等敏感信息。',
        trailing: data.enabled
            ? FilledButton.tonalIcon(
                onPressed: _busy ? null : _edit,
                icon: const Icon(Icons.add),
                label: const Text('添加记忆'),
              )
            : null,
      ),
      if (_busy) const LinearProgressIndicator(),
      if (data.items.isEmpty)
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 36),
          child: Center(child: Text('还没有个人记忆')),
        ),
      for (final item in data.items) _card(item, data.enabled),
    ],
  );

  Widget _card(AiMemory item, bool enabled) => Card(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 8, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  item.kind.label,
                  style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
              if (enabled)
                IconButton(
                  tooltip: '编辑记忆',
                  onPressed: _busy ? null : () => _edit(item),
                  icon: const Icon(Icons.edit_outlined),
                ),
              IconButton(
                tooltip: '删除记忆',
                onPressed: _busy ? null : () => _delete(item),
                icon: const Icon(Icons.delete_outline),
              ),
            ],
          ),
          Text(item.topic, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(item.text),
          const SizedBox(height: 10),
          Text(
            '${item.inferred ? '经你确认的推断' : '主动保存'} · ${MaterialLocalizations.of(context).formatCompactDate(item.updatedAt)}',
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    ),
  );
}
