import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:ubaa_app/domain.dart';

import '../../common/search_field.dart';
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
  final _search = TextEditingController();
  bool _showSearch = false;
  ({AiMemory item, bool deleted})? _undoable;

  @override
  void dispose() {
    if (widget.service case final Listenable service)
      service.removeListener(_reload);
    _search.dispose();
    super.dispose();
  }

  List<AiMemory>? _items;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.service case final Listenable service)
      service.addListener(_reload);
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
      final items = await widget.service.read();
      if (mounted) _items = items;
    } on Object catch (error) {
      _items = null;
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

  Future<void> _delete([AiMemory? item]) async {
    final confirmed = await _confirm(
      item == null ? '清空个人记忆？' : '删除这条记忆？',
      item == null
          ? '将清空当前账号的全部个人记忆。此操作不删除历史对话，清空后无法恢复。'
          : '立即删除这条记忆，不影响其他记忆和对话。在本页可撤销最近一次删除，离开后无法恢复。',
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

  Widget _undo(AiMemory old, {required bool deleted}) => Card.outlined(
    margin: const EdgeInsets.only(bottom: 12),
    child: ListTile(
      title: Text(deleted ? '已删除一条记忆' : '已修改一条记忆'),
      subtitle: Text(deleted ? '撤销会把原内容重新保存为一条记忆。' : '撤销会把原内容恢复到这条记忆。'),
      trailing: TextButton(
        onPressed: _busy
            ? null
            : () => _reload(() async {
                await widget.service.save(
                  id: deleted ? null : old.id,
                  content: old.content,
                );
                _undoable = null;
              }, '已恢复记忆'),
        child: Text(deleted ? '撤销删除' : '撤销编辑'),
      ),
    ),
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
    final items = _items;
    final wide = MediaQuery.sizeOf(context).width >= 600;
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: UbaaTheme.appBarHeight(wide),
        titleSpacing: 4,
        title: const Text('个人记忆'),
        actions: [
          if (_showSearch || items?.isNotEmpty == true)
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
          if (items != null && items.isNotEmpty)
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
                              onPressed: _delete,
                              child: const Text('清空记忆'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  )
                : items == null
                ? const LoadingPlaceholder()
                : _list(items),
          ),
        ),
      ),
    );
  }

  Widget _list(List<AiMemory> all) {
    final query = _search.text.trim().toLowerCase();
    final items = query.isEmpty
        ? all
        : all
              .where((item) => item.content.toLowerCase().contains(query))
              .toList();
    return ListView(
      padding: EdgeInsets.all(
        UbaaTheme.pagePadding(MediaQuery.sizeOf(context).width),
      ),
      children: [
        UiSectionHeader(
          title: '本机记忆',
          subtitle: '按账号保存在本机，助手会在对话中自动参考和维护。',
          trailing: FilledButton.tonalIcon(
            onPressed: _busy ? null : _edit,
            icon: const Icon(Icons.add),
            label: const Text('添加记忆'),
          ),
        ),
        if (_showSearch)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: UiSearchField(
              controller: _search,
              hintText: '搜索记忆内容',
              onChanged: (_) => setState(() {}),
            ),
          ),
        if (_undoable case final undo?) _undo(undo.item, deleted: undo.deleted),
        if (_busy) const LinearProgressIndicator(),
        if (all.isNotEmpty && items.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 36),
            child: Center(child: Text('没有匹配的记忆')),
          ),
        if (all.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 36),
            child: Center(child: Text('还没有个人记忆')),
          ),
        for (final item in items) _card(item),
      ],
    );
  }

  Widget _card(AiMemory item) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(item.content, style: theme.textTheme.bodyLarge),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    MaterialLocalizations.of(
                      context,
                    ).formatCompactDate(item.updatedAt),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '编辑记忆',
                  onPressed: _busy ? null : () => _edit(item),
                  icon: const Icon(Icons.edit_outlined, size: 20),
                ),
                IconButton(
                  tooltip: '删除记忆',
                  onPressed: _busy ? null : () => _delete(item),
                  icon: const Icon(Icons.delete_outline, size: 20),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
