import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_domain/ubaa_domain.dart';

import '../../common/section.dart';
import '../../common/search_field.dart';
import '../../shared/dialogs/confirmation.dart';
import '../../shared/dialogs/form_page.dart';
import '../../shared/dialogs/scope_boundary.dart';
import '../../shared/loading.dart';
import '../../theme.dart';
import 'memory_editor.dart';
import 'study.dart';

class AiMemoriesPage extends StatefulWidget {
  const AiMemoriesPage({
    required this.service,
    this.courseHub,
    required this.generation,
    super.key,
  });
  final AiMemoryService service;
  final CourseHubSnapshot Function()? courseHub;
  final ValueListenable<int> generation;
  @override
  State<AiMemoriesPage> createState() => _AiMemoriesPageState();
}

class _AiMemoriesPageState extends State<AiMemoriesPage> {
  final _search = TextEditingController();
  bool _showSearch = false;
  ({AiMemory item, bool deleted})? _undoable;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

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
          ? '将清空当前账号的全部个人记忆。此操作不删除对话，也不改变记忆开关。下次同步时其他设备也会删除，清空后无法恢复。'
          : '立即删除这条记忆，不影响其他记忆和对话。下次同步时其他设备也会删除。在本页可撤销最近一次删除，离开后无法恢复。',
      item == null ? '确认清空' : '确认删除',
      danger: true,
    );
    if (!confirmed || !_current) return;
    await _reload(() async {
      if (item == null) {
        _undoable = null;
        _search.clear();
        _showSearch = false;
        await widget.service.clear();
      } else {
        await widget.service.delete(item.id);
        if (mounted) _undoable = (item: item, deleted: true);
      }
    }, item == null ? '个人记忆已清空' : null);
  }

  Widget _undo(AiMemory old, {required bool deleted, required bool enabled}) =>
      ListTile(
        title: Text(deleted ? '已删除一条记忆' : '已修改一条记忆'),
        subtitle: Text(
          enabled
              ? (deleted ? '撤销会把原内容作为新记忆主动保存。' : '撤销会把原内容重新保存到这条记忆。')
              : '启用后可撤销，离开本页后无法恢复。',
        ),
        trailing: enabled
            ? TextButton(
                onPressed: _busy
                    ? null
                    : () => _reload(() async {
                        await widget.service.save(
                          id: deleted ? null : old.id,
                          kind: old.kind,
                          topic: old.topic,
                          text: old.text,
                          study: old.study,
                        );
                        _undoable = null;
                      }, '已恢复记忆'),
                child: Text(deleted ? '撤销删除' : '撤销编辑'),
              )
            : null,
      );

  Future<void> _edit([AiMemory? item]) async {
    final saved = await showUiPage<bool>(
      context,
      builder: (_) => UiScopeBoundary(
        generation: widget.generation,
        child: AiMemoryEditor(
          generation: widget.generation,
          service: widget.service,
          item: item,
          courseHub: widget.courseHub,
        ),
      ),
    );
    if (_current && saved == true) {
      _undoable = item == null ? null : (item: item, deleted: false);
      await _reload();
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = _data;
    return Scaffold(
      appBar: AppBar(
        title: const Text('个人记忆'),
        actions: [
          if (_showSearch || data?.items.isNotEmpty == true)
            IconButton(
              tooltip: _showSearch ? '关闭搜索' : '搜索记忆',
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      _showSearch = !_showSearch;
                      _search.clear();
                    }),
              icon: Icon(_showSearch ? Icons.close : Icons.search),
            ),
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

  void _review(List<AiMemory> notes) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => UiScopeBoundary(
          generation: widget.generation,
          child: StudyReviewPage(notes: notes),
        ),
      ),
    );
  }

  Widget _list(AiMemorySnapshot data) {
    final query = _search.text.trim().toLowerCase();
    final items = query.isEmpty
        ? data.items
        : data.items
              .where(
                (item) =>
                    item.kind.label.contains(query) ||
                    item.topic.toLowerCase().contains(query) ||
                    item.studyLabel.toLowerCase().contains(query) ||
                    item.text.toLowerCase().contains(query),
              )
              .toList();
    final notes = items
        .where((item) => item.kind == AiMemoryKind.learningExperience)
        .toList();
    return ListView(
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
        if (_showSearch)
          UiSearchField(
            controller: _search,
            hintText: '搜索主题、内容、课程或学期',
            onChanged: (_) => setState(() {}),
          ),
        if (data.enabled && notes.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : () => _review(notes),
              icon: const Icon(Icons.style_outlined),
              label: const Text('跨课程复习'),
            ),
          ),
        if (data.enabled) ?goalReminder(items, _busy ? null : _edit),
        if (_undoable case final undo?)
          _undo(undo.item, deleted: undo.deleted, enabled: data.enabled),
        if (_busy) const LinearProgressIndicator(),
        if (data.items.isNotEmpty && items.isEmpty)
          const Center(child: Text('没有匹配的记忆')),
        if (data.items.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 36),
            child: Center(child: Text('还没有个人记忆')),
          ),
        for (final item in items) _card(item, data.enabled),
      ],
    );
  }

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
              if (enabled && item.kind == AiMemoryKind.goal)
                Tooltip(
                  message: '编辑记忆',
                  child: TextButton(
                    onPressed: _busy ? null : () => _edit(item),
                    child: const Text('跟进目标'),
                  ),
                )
              else if (enabled)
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
          if (item.studyLabel.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                item.studyLabel,
                style: Theme.of(context).textTheme.bodySmall,
              ),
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
